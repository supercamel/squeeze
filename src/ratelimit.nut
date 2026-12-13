// All operations run synchronously on one server's GLib loop. Times are
// monotonic microseconds. One token costs one period in integer credit.
return function(S) {
    local GLib=import("GLib")
    local positive=function(n,max) {
        if (typeof n!="integer" || n<1 || n>max) throw "invalid rate limit"
        return n
    }
    local policy=function(spec,maximum=1000000) {
        if (typeof spec!="table" || !("rate" in spec) || !("burst" in spec))
            throw "expected rate and burst"
        foreach (k,_ in spec)
            if (k!="rate" && k!="burst" && k!="periodMs") throw "unknown rate field"
        local rate=positive(spec.rate,maximum), burst=positive(spec.burst,maximum)
        local period=positive("periodMs" in spec?spec.periodMs:1000,3600000)*1000
        return {rate=rate,cost=period,capacity=period*burst}
    }
    local bucket=@(p,now) {spec=p,at=now,credit=p.capacity}
    local waitFor=function(b,now,n) {
        local p=b.spec
        if (now>b.at) {
            local elapsed=now-b.at, missing=p.capacity-b.credit
            // Saturate before multiplying, even after a long idle interval.
            b.credit=elapsed>=(missing+p.rate-1)/p.rate?p.capacity:b.credit+elapsed*p.rate
            b.at=now
        }
        if (b.credit>=p.cost*n) return 0
        local second=p.rate*1000000
        return (p.cost*n-b.credit+second-1)/second
    }
    // Check every applicable bucket before committing any debit.
    local take=function(list,now,n=1) {
        local delay=0
        foreach (b in list) {
            local wait=waitFor(b,now,n)
            if (wait>delay) delay=wait
        }
        if (!delay) foreach (b in list) b.credit-=b.spec.cost*n
        return delay
    }
    local defaults={
        upload={rate=134217728,burst=268435456},uploadPerIp={rate=16777216,burst=33554432},
        download={rate=134217728,burst=268435456},downloadPerIp={rate=16777216,burst=33554432},
        requests={rate=1000,burst=2000}, requestsPerIp={rate=100,burst=200},
        starts={rate=500,burst=1000}, startsPerIp={rate=40,burst=80},
        handshakes={rate=100,burst=200}, handshakesPerIp={rate=20,burst=40},
        messages={rate=2000,burst=4000}, messagesPerIp={rate=100,burst=200}
    }
    // GIO and inet_ntop provide numeric, canonical addresses. Group mapped
    // IPv4 addresses with the equivalent IPv4 peer across listener families.
    S.peerKey <- function(ip) {
        if (typeof ip!="string" || !ip.len()) throw "missing peer address"
        return ip.find("::ffff:")==0 && ip.find(".")!=null?ip.slice(7):ip
    }
    S.RateLimiter <- class {
        clock=null
        specs=null
        shared=null
        peers=null
        first=null
        last=null
        active=null
        counts=null
        rules=null
        maxPeers=8192
        expiry=120000000
        perIp=24
        constructor(options={},now=null) {
            if (typeof options!="table") throw "expected rate options"
            clock=now==null?@() GLib.get_monotonic_time():now
            foreach (k,v in options) {
                if (k=="maxPeers") maxPeers=positive(v,1000000)
                else if (k=="idleMs") expiry=positive(v,86400000)*1000
                else if (k=="connectionsPerIp") perIp=positive(v,1000000)
                else if (!(k in defaults)) throw "unknown rate option: "+k
            }
            rules=[]
            active={}
            peers={}
            shared={}
            specs={}
            counts={requestsAccepted=0,requestsRejected=0,connectionsAccepted=0,connectionsRejected=0,
                    handshakesAccepted=0,handshakesRejected=0,messagesAccepted=0,messagesRejected=0,
                    uploadBytes=0,downloadBytes=0,uploadRejected=0,downloadRejected=0,
                    tableFull=0,expired=0}
            local t=clock()
            foreach (k,def in defaults) {
                local bytes=k.find("upload")==0 || k.find("download")==0
                local p=policy(k in options?options[k]:def,bytes?1073741824:1000000)
                if (k.find("PerIp")!=null) {
                    specs[k]<-p
                    extendExpiry(p)
                } else shared[k]<-bucket(p,t)
            }
        }
        function extendExpiry(p) {
            local refill=(p.capacity+p.rate-1)/p.rate
            if (refill>expiry) expiry=refill
        }
        function rule(method,path,spec) {
            local p=policy(spec)
            extendExpiry(p)
            rules.append({method=method,path=path,spec=p})
        }
        // The age list stores IP keys, avoiding VM reference cycles. It
        // contains exactly one entry per tracked peer, never one per hit.
        function unlink(ip,row) {
            if (row.prev==null) first=row.next
            else peers[row.prev].next=row.next
            if (row.next==null) last=row.prev
            else peers[row.next].prev=row.prev
        }
        function expire(now) {
            // Bound cleanup work after a long pause. Continue on later calls.
            for (local i=0;i<16 && first!=null;++i) {
                local ip=first, row=peers[ip]
                if (now-row.at<expiry) break
                unlink(ip,row)
                delete peers[ip]
                ++counts.expired
            }
        }
        function lookup(ip,now) {
            expire(now)
            local row
            if (ip in peers) {
                row=peers[ip]
                if (ip==last) {row.at=now;return row}
                unlink(ip,row)
            } else {
                if (peers.len()>=maxPeers) {++counts.tableFull;return null}
                row={at=now,prev=null,next=null,buckets={}}
                peers[ip]<-row
            }
            row.at=now
            row.prev=last
            row.next=null
            if (last==null) first=ip
            else peers[last].next=ip
            last=ip
            return row
        }
        function localBucket(row,key,p,now) {
            if (!(key in row.buckets)) row.buckets[key]<-bucket(p,now)
            return row.buckets[key]
        }
        function open(ip,tls) {
            if (ip in active && active[ip]>=perIp) {++counts.connectionsRejected;return false}
            local now=clock(), row=lookup(ip,now)
            if (!row) {++counts.connectionsRejected;return false}
            local list=[shared.starts,localBucket(row,"starts",specs.startsPerIp,now)]
            if (tls) {
                list.append(shared.handshakes)
                list.append(localBucket(row,"tls",specs.handshakesPerIp,now))
            }
            if (take(list,now)) {
                ++counts.connectionsRejected
                if (tls) ++counts.handshakesRejected
                return false
            }
            if (!(ip in active)) active[ip]<-0
            ++active[ip]
            ++counts.connectionsAccepted
            if (tls) ++counts.handshakesAccepted
            return true
        }
        function close(ip) {
            if (--active[ip]==0) delete active[ip]
        }
        function request(ip,req,matchPath) {
            local now=clock(), row=lookup(ip,now)
            if (!row) {++counts.requestsRejected;S.fail(503)}
            local list=[shared.requests,localBucket(row,"http",specs.requestsPerIp,now)]
            foreach (i,r in rules) {
                if ((r.method==req.method || (r.method=="GET" && req.method=="HEAD")) &&
                    matchPath(r.path,req.path)!=null) list.append(localBucket(row,i,r.spec,now))
            }
            local retry=take(list,now)
            if (retry) {
                ++counts.requestsRejected
                throw {httpError=429,retryAfter=retry}
            }
            ++counts.requestsAccepted
        }
        function payload(ip,key,n) {
            if (!n) return
            local now=clock(), row=lookup(ip,now)
            if (!row) {++counts[key+"Rejected"];S.fail(503)}
            local localSpec=specs[key+"PerIp"]
            local list=[shared[key],localBucket(row,key,localSpec,now)]
            // A payload larger than a full bucket can never fit after retry.
            foreach (b in list) if (n>b.spec.capacity/b.spec.cost) {
                ++counts[key+"Rejected"]
                S.fail(key=="upload"?413:503)
            }
            local wait=take(list,now,n)
            if (wait) {
                ++counts[key+"Rejected"]
                throw {httpError=429,retryAfter=wait}
            }
            counts[key+"Bytes"]+=n
        }
        function message(ip) {
            local now=clock(), row=lookup(ip,now)
            if (!row || take([shared.messages,localBucket(row,"ws",specs.messagesPerIp,now)],now)) {
                ++counts.messagesRejected
                return false
            }
            ++counts.messagesAccepted
            return true
        }
        function stats() {
            expire(clock())
            local snapshot=clone counts
            snapshot.trackedPeers<-peers.len()
            snapshot.activePeers<-active.len()
            return snapshot
        }
    }
    S.retryHeader <- function(err) {
        if (typeof err=="table" && "httpError" in err && err.httpError==429 &&
            "retryAfter" in err && typeof err.retryAfter=="integer" && err.retryAfter>0)
            return "Retry-After: "+err.retryAfter+"\r\n"
        return ""
    }
}
