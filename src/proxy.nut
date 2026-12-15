// A dedicated HTTPS listener. Only configured loopback HTTP origins are dialled.
return function(S) {
    local Gio=import("Gio"), GLib=import("GLib")
    local methods=["GET","HEAD","POST","PUT","PATCH","DELETE","OPTIONS"]
    local hop={}
    foreach (k in ["connection","keep-alive","proxy-connection","proxy-authorization",
                   "proxy-authenticate","transfer-encoding","content-length","upgrade","te","trailer"])
        hop[k]<-true

    local originFor=function(url) {
        if (typeof url=="string") foreach (host in ["127.0.0.1","localhost","[::1]"]) {
            local prefix="http://"+host+":"
            if (url.find(prefix)!=0) continue
            local port
            try {port=S.number(url.slice(prefix.len()),10,65535)} catch (_) {break}
            if (port && url==prefix+port) {
                local ip=host=="[::1]"?"::1":"127.0.0.1"
                local names=ip=="::1"?[url]:["http://127.0.0.1:"+port,"http://localhost:"+port]
                local address=Gio.InetSocketAddress.new(Gio.InetAddress.new_from_string(ip),port)
                return {address=address,authority=url.slice(7),names=names,idle=[],waiting=[],
                    preferReuse=false,retryAt=0,due=0,checking=false,healthy=null}
            }
        }
        throw "expected a loopback HTTP origin with an explicit port"
    }

    S.proxyOrigin <- originFor

    // The front end already validated the target and decoded request framing.
    // Build a fresh HTTP/1.1 message on a dedicated socket for this exchange.
    local requestHead=function(req,settings,origin,encoding) {
        local h=req.headers, colon=h.host.find(":")
        // A local app accepts its own listener authority. Keep the original
        // client-facing authority in X-Forwarded-Host for all mappings.
        local localHost="worker" in settings || !settings.preserveHost
        local authority=localHost?origin.authority:h.host
        local lines=[req.method+" "+req.target+" HTTP/1.1","Host: "+authority,
            "X-Forwarded-Host: "+h.host,"X-Forwarded-Proto: https",
            "X-Forwarded-Port: "+(colon==null?"443":h.host.slice(colon+1)),
            "X-Forwarded-For: "+req.peerIp,"Accept-Encoding: "+encoding,
            req.upgrade?"Connection: Upgrade":settings.pool?"Connection: keep-alive":"Connection: close"]
        if (req.upgrade) lines.append("Upgrade: websocket")
        foreach (name,value in h) {
            if (name=="sec-websocket-extensions" || (!settings.cookies && name=="cookie") || name in hop || name=="host" || name=="expect" || name=="accept-encoding" ||
                name=="forwarded" || name=="x-real-ip" || name.find("x-forwarded-")==0 ||
                name.find("_")!=null) continue
            if (localHost && name=="origin" && S.sameOrigin(req,value)) value="http://"+authority
            lines.append(name+": "+value)
        }
        if (req.body.len() || "content-length" in h || req.chunked)
            lines.append("Content-Length: "+req.body.len())
        return lines.append("").append("").join("\r\n")
    }

    // Share the server's bounded line reader, partial writes and cancellable
    // GIO operations. Response framing differs from incoming request framing.
    local Upstream=class extends S.Stream {
        socket=null

        // Parse complete status and header lines without a task per line.
        // The stream reader handles lines split across reads.
        function bufferedLine(limit) {
            local end=buffered.find("\r\n",offset)
            if (end==null) return null
            if (end+2-offset>limit) S.fail(502)
            local raw=buffered.slice(offset,end)
            if (!S.field(raw)) throw "invalid upstream header"
            offset=end+2
            return raw
        }
        async function readFields(budget) {
            // The blank line can be followed by arbitrary body bytes.
            // Only search for a block when the first line is nonempty.
            if (offset<buffered.len() && buffered[offset]!=13) {
                local end=buffered.find("\r\n\r\n",offset)
                if (end!=null) {
                    budget.bytes-=end+4-offset
                    if (budget.bytes<0) S.fail(502)
                    local lines=buffered.slice(offset,end).split("\r\n",budget.count+1)
                    budget.count-=lines.len()
                    if (budget.count<0) throw "too many upstream headers"
                    offset=end+4
                    foreach (i,raw in lines) lines[i]=S.parseResponseField(raw)
                    return lines
                }
            }
            local fields=[]
            while (true) {
                local raw=bufferedLine(budget.bytes)
                if (raw==null) raw=await line(budget.bytes,502)
                budget.bytes-=raw.len()+2
                if (!raw.len()) return fields
                if (--budget.count<0) throw "too many upstream headers"
                fields.append(S.parseResponseField(raw))
            }
        }
        async function readResponse() {
            // Informational responses share a single header budget.
            local budget={bytes=limits.headerBytes,count=limits.headers}
            while (true) {
                if (offset==buffered.len()) await fill()
                local status=bufferedLine(budget.bytes)
                if (status==null) status=await line(budget.bytes,502)
                budget.bytes-=status.len()+2
                if (status.len()<12 || (status.slice(0,9)!="HTTP/1.1 " &&
                    status.slice(0,9)!="HTTP/1.0 ") || (status.len()>12 && status[12]!=32))
                    throw "invalid upstream status line"
                local code=S.number(status.slice(9,12),10,599,502)
                if (code<100 || code==101) throw "unsupported upstream status"
                local fields=await readFields(budget)
                if (code>=200) return {code=code,fields=fields,persistent=status.slice(0,8)=="HTTP/1.1"}
            }
        }
        // Forward available bytes immediately, even when the upstream writes
        // less than one output block. Only close-delimited bodies end at EOF.
        async function copyBytes(count,width,write) {
            while (count==null || count>0) {
                if (offset==buffered.len()) {
                    local bytes=await readBlock()
                    if (!bytes.get_size()) {
                        if (count==null) return
                        throw "incomplete upstream body"
                    }
                    buffered=bytes.get_data()
                    offset=0
                }
                local n=min(width,buffered.len()-offset)
                if (count!=null) {n=min(n,count);count-=n}
                local start=offset
                offset+=n
                await write(buffered.slice(start,offset))
            }
        }
        function blockSize() {
            local width=min(16384,min(limits.responseBytes,limits.codecBytes))
            return min(width,min(limits.outputBytes,limits.outputBytesPerIp))
        }
        async function pump(reply,write) {
            local width=blockSize()
            if (!reply.chunked) {
                await copyBytes(reply.length,width,write)
                return
            }
            local remaining=limits.chunks
            while (true) {
                local sizeLine=await line(limits.headerBytes,502)
                local ext=sizeLine.find(";")
                local size=S.number(ext==null?sizeLine:sizeLine.slice(0,ext),16,9223372036854775807,502)
                if (!size) {
                    // Trailers are local to the upstream connection.
                    await readFields({bytes=limits.headerBytes,count=limits.headers})
                    return
                }
                if (--remaining<0) throw "too many upstream chunks"
                await copyBytes(size,width,write)
                if ((await exact(2))!="\r\n") throw "invalid upstream chunk"
            }
        }
    }
    if ("inline_async" in sqgi)
        foreach (name in ["readResponse","readFields"])
            Upstream[name] <- sqgi.inline_async(Upstream[name])

    local location=function(value,origin,host) {
        local lower=value.tolower()
        local names=clone origin.names
        names.append("http://"+host.tolower())
        foreach (prefix in names) if (lower.find(prefix)==0) {
            local suffix=value.slice(prefix.len())
            if (!suffix.len() || "/?#".find(suffix.slice(0,1))!=null)
                return "https://"+host+suffix
        }
        return value
    }
    // A backend may set cookies for its own host only.
    local hostCookie=function(value) {
        local secure=false
        foreach (i,part in split(value,";")) {
            if (!i) continue
            local eq=part.find("=")
            local name=S.trim(eq==null?part:part.slice(0,eq)).tolower()
            if (name=="domain") throw "cross-host cookie"
            if (name=="secure") secure=true
        }
        return secure?value:value+"; Secure"
    }
    local response=function(head,origin,req,res,settings,encoding) {
        local fields=head.fields, code=head.code
        // Copy the hop-by-hop set only when Connection adds per-response names.
        local skip=hop
        foreach (pair in fields) if (pair[0]=="connection") {
            if (skip==hop) skip=clone hop
            foreach (name in S.list(pair[1].tolower())) {
                if (name=="close") head.persistent=false
                skip[name]<-true
            }
        }
        local mime="application/octet-stream", length=null, chunked=false, seen={}, accel=null
        foreach (pair in fields) {
            local name=pair[0], value=pair[1]
            if (name=="content-length") {
                if (length!=null || chunked) throw "ambiguous upstream length"
                length=S.number(value,10,9223372036854775807,502)
            } else if (name=="transfer-encoding") {
                if (length!=null || chunked || value.tolower()!="chunked")
                    throw "unsupported upstream transfer encoding"
                chunked=true
            }
            if (name in skip || name=="alt-svc" || name=="server") continue
            if (name in seen && name!="set-cookie") throw "repeated upstream header"
            seen[name]<-true
            if (name=="content-type") {mime=value;continue}
            if (name=="content-encoding" && value.tolower()!="identity" && value.tolower()!=encoding)
                throw "unexpected encoding"
            if (!res) {
                if (name=="x-accel-redirect") accel=value
                continue
            }
            if (name=="set-cookie" && !settings.cookies) continue
            // The parser hands us a fresh pair, even for a default field.
            if (name=="location" || name=="content-location")
                pair[1]=location(value,origin,req.headers.host)
            if (name=="set-cookie") pair[1]=hostCookie(value)
            res.headers.append(pair)
        }
        if (res) res.status(code)
        return {mime=mime,accel=accel,length=length,chunked=chunked,
            persistent=head.persistent,empty=code==204 || code==205 || code==304}
    }

    // A handler for a single application route. Reuse the reverse proxy's
    // parser and framing, but let the app own all client-facing headers.
    S.proxyRoute <- function(url,options={}) {
        local origin=originFor(url), client=Gio.SocketClient.new()
        client.set_enable_proxy(false)
        local headers={}, rewrite=null, inspect=null, timeout=null
        foreach (k,v in options) {
            if (k=="headers" && typeof v=="array") {
                foreach (key in v) {
                    if (typeof key!="string" || !S.token(key)) throw "invalid proxy header"
                    local name=key.tolower()
                    if (name in hop || name=="host" || name=="expect" || name=="accept-encoding" ||
                        name=="forwarded" || name=="x-real-ip" || name.find("x-forwarded-")==0 ||
                        name.find("_")!=null) throw "reserved proxy header"
                    headers[name]<-true
                }
            } else if (k=="target" && typeof v=="function") rewrite=v
            else if (k=="onResponse" && typeof v=="function") inspect=v
            else if (k=="timeoutMs" && typeof v=="integer" && v>0 && v<=3600000) timeout=v
            else throw "invalid proxy route option"
        }
        return async function(req,res) {
            local limits=res.charge.server.limits
            local target=rewrite?rewrite(req):req.target
            if (methods.find(req.method)==null || req.upgrade) S.fail(405)
            if (typeof target!="string" || target.find("/")!=0 || target.find("//")==0) S.fail(400)
            local lines=[req.method+" "+target+" HTTP/1.1","Host: "+req.headers.host,
                "X-Forwarded-Proto: "+(req.secure?"https":"http"),"X-Forwarded-For: "+req.peerIp,
                "X-Real-IP: "+req.peerIp,"Connection: close","Accept-Encoding: identity"]
            foreach (name,_ in headers) if (name in req.headers) lines.append(name+": "+req.headers[name])
            if (req.body.len() || req.method=="POST" || req.chunked || "content-length" in req.headers)
                lines.append("Content-Length: "+req.body.len())
            S.parseHead(lines,limits)
            local upstream=null, pending=null, timer=null
            local ms=timeout?timeout:max(1,limits.handlerMs*9/10)
            timer=sqgi.timeout_add(ms,function() {
                timer=null
                if (upstream) upstream.abort()
                else if (pending) pending.cancel("upstream connect timeout")
                return false
            })
            local head, reply, parts=[], batch=[], size=0, handled=false, appError=false
            try {
                pending=client.connect_async(origin.address)
                local raw=await pending
                upstream=Upstream(raw,limits)
                if (timer==null || req.cancelled) throw "expired"
                await upstream.send(lines.append("").append("").join("\r\n"))
                if (req.body.len()) await upstream.send(req.body)
                head=await upstream.readResponse()
                reply=response(head,origin,req,null,null,"identity")
                if (inspect) {
                    appError=true
                    handled=inspect(req,res,{status=head.code,mime=reply.mime,accel=reply.accel})==true
                    appError=false
                }
                if (!handled && !reply.empty) {
                    if (reply.length!=null && reply.length>limits.responseBytes) throw "upstream too large"
                    if (req.method!="HEAD") await upstream.pump(reply,async function(part) {
                        size+=part.len()
                        if (req.cancelled || size>limits.responseBytes) throw "upstream too large"
                        appError=true
                        res.charge.output(size)
                        appError=false
                        // Bound per-fragment storage even on short reads.
                        batch.append(part)
                        if (batch.len()==128) {parts.append(S.concat(batch));batch.clear()}
                    })
                }
            } catch (e) {
                if (upstream) upstream.abort()
                if (timer==null) S.fail(504)
                sqgi.source_remove(timer)
                if (appError) throw e
                S.fail(502)
            }
            sqgi.source_remove(timer)
            upstream.abort()
            if (handled) return
            res.status(head.code)
            if (reply.empty) return
            if (req.method=="HEAD") return res.stream(function(_) {},reply.mime,reply.length)
            if (batch.len()) parts.append(S.concat(batch))
            res.bytes(S.concat(parts),reply.mime)
        }
    }

    // Apply Squeeze's browser defaults only when a backend hasn't supplied
    // its own policy. Keep the usual cache restrictions and Origin checks.
    local Browser=class extends S.Security {
        function apply(res,plan) {
            base.apply(res,plan,true)
        }
    }

    // Use the normal admission path, including authentication and body limits.
    // The chosen route captures its destination before any handler runs.
    local Front=class extends S.DevelopmentServer {
        destinations=null
        // Service reload swaps a prepared snapshot in one main-loop turn.
        // Each handshake and each admitted handler keeps its own reference.
        credentials=null
        function accept(raw,cert,listenerHosts=null) {
            return base.accept(raw,credentials?credentials:cert,listenerHosts)
        }
        function activate(next,cert) {
            hosts=next.hosts
            destinations=next.destinations
            if (!codecBudget) codecBudget=next.codecBudget
            credentials=cert
            probes=next.probes
            cursor=0
        }
        probes=null
        cursor=0
        checking=0
        async function probe(item) {
            local peer=item.peer
            peer.checking=true
            ++checking
            local client=Gio.SocketClient.new()
            client.set_enable_proxy(false)
            client.set_timeout(2)
            try {
                local connection=await client.connect_async(peer.address)
                connection.close(null)
                peer.healthy=true
                peer.retryAt=0
            } catch (_) {
                peer.healthy=false
                peer.retryAt=GLib.get_monotonic_time()+item.interval
            }
            peer.checking=false
            --checking
        }
        function monitor() {
            local owner=this
            sqgi.timeout_add(250,function() {
                if (owner.stopping) return false
                local now=GLib.get_monotonic_time(), count=owner.probes.len()
                for (local i=0;i<count && owner.checking<8;++i) {
                    local item=owner.probes[owner.cursor]
                    owner.cursor=(owner.cursor+1)%count
                    if (item.peer.checking || item.peer.due>now) continue
                    item.peer.due=now+item.interval
                    owner.probe(item)
                }
                return true
            })
        }
        function mapHosts(bindings,port) {
            probes=[]
            local authorities=[]
            destinations={}
            foreach (name,route in bindings) {
                if (route.site.healthMs) foreach (peer in route.site.origins)
                    probes.append({name=name,peer=peer,interval=route.site.healthMs*1000})
                local key=name+":"+port
                destinations[key]<-route
                authorities.append(key)
                if (port==443) {
                    destinations[name]<-route
                    authorities.append(name)
                }
            }
            allow_hosts(authorities)
        }
        function admit(req,ip,listenerHosts=null) {
            local plan=base.admit(req,ip,listenerHosts)
            if (req.upgrade) {
                local site=destinations[req.headers.host.tolower()].site
                if (!site.webSockets) S.fail(404)
                local grant=site.policy.access.admit(provider,req,{})
                if (grant) plan.recheck=grant.recheck
                S.handshake(req,{sameOrigin=true,requireOrigin=true,protocols=[]})
                plan.socketSite<-site
                plan.handlerMs=site.policy.handlerMs
            }
            return plan
        }
        function exchange(conn,req,keep,plan,charge) {
            if (!req.upgrade) return base.exchange(conn,req,keep,plan,charge)
            return socketExchange(conn,req,plan)
        }
        async function socketExchange(conn,req,plan) {
            local site=plan.socketSite, ip=conn.peer
            reserveSocket(ip)
            try {
                local count=site.origins.len()
                local origin=site.origins[site.cursor]
                site.cursor=(site.cursor+1)%count
                local client=Gio.SocketClient.new()
                client.set_enable_proxy(false)
                local task=client.connect_async(origin.address), raw
                conn.pendingControl=task
                try {raw=await task} catch (_) {S.fail(502)}
                conn.pendingControl=null
                local upstream=Upstream(raw,limits)
                await S.proxyWebSocket(conn,req,upstream,requestHead(req,site,origin,"identity"),this,plan.recheck)
            } catch (err) {releaseSocket(ip);throw err}
            releaseSocket(ip)
            return false
        }
        function inspectBrowser(req) {
            local site=destinations[req.headers.host.tolower()].site
            if (site.allow) {
                local peer=Gio.InetAddress.new_from_string(req.peerIp), allowed=false
                foreach (mask in site.allow) if (mask.matches(peer)) {allowed=true;break}
                if (!allowed) S.fail(403)
            }
            if (site.rates) site.rates.request(req.peerIp,req,null)
            // An API client may authenticate explicitly without a browser
            // Origin. Never grant the exception to cookie-bearing requests.
            local policy=site.browser?site.browser:browser, h=req.headers
            if (site.api && !("origin" in h) && !("cookie" in h) && "authorization" in h &&
                h.authorization.len()>7 && startswith(h.authorization.tolower(),"bearer ")) {
                local api=clone policy
                api.csrf=false
                return api.inspect(req)
            }
            return policy.inspect(req)
        }
        function selectRoute(req) {
            if (req.target=="*" || methods.find(req.method)==null)
                return {route=null,allowed=clone methods}
            return {route=destinations[req.headers.host.tolower()],params={}}
        }
    }

    // An idle connection is eligible only after a complete length-delimited
    // response with no extra bytes. Never replay a request after a write.
    local io=GLib.IOCondition
    local activity=io.in|io.hup|io.err
    local clean=function(stream) {
        if (stream.expired || stream.offset!=stream.buffered.len()) return false
        // Each upstream owns one socket. Poll it again on every handoff.
        if (stream.socket==null) stream.socket=stream.raw.get_socket()
        return !stream.socket.condition_check(activity)
    }
    local idleCount=0
    // A burst can fill the idle pool and immediately empty it again. Only
    // after discarding a reusable connection, give the next replies a brief
    // chance to satisfy new requests. A slow backend resumes normal dialing.
    local handoffMs=2
    local waitForReturn=function(origin) {
        local waiter={ready=sqgi.Task(),timer=null}
        waiter.timer=sqgi.timeout_add(handoffMs,function() {
            origin.preferReuse=false
            origin.waiting.remove(origin.waiting.find(waiter))
            waiter.ready.resolve(null)
            return false
        })
        origin.waiting.append(waiter)
        return waiter.ready
    }
    local release=function(origin,stream,settings,reply) {
        if (!settings.pool || !reply.persistent || reply.length==null || !clean(stream)) {
            stream.abort()
            return
        }
        if (origin.idle.len()>=settings.pool) {
            origin.preferReuse=true
            stream.abort()
            return
        }
        stream.disarm()
        stream.buffered=""
        stream.offset=0
        if (origin.waiting.len()) {
            local next=origin.waiting.remove(0)
            sqgi.source_remove(next.timer)
            next.ready.resolve(stream)
            return
        }
        if (idleCount>=128) {stream.abort();return}
        origin.idle.append(stream)
        ++idleCount
        stream.onAbort=function() {
            local i=origin.idle.find(stream)
            if (i!=null) {
                origin.idle.remove(i)
                --idleCount
                origin.preferReuse=false
            }
        }
        stream.arm(5000)
    }
    local optionsFor=function(options,limits) {
        if (typeof options!="table") throw "expected proxy options"
        local route={}, site={preserveHost=true,api=false,allow=null,browser=null,rates=null,cookies=true,
            webSockets=false,compression=false,pool=0,healthMs=0,cursor=0,origins=[]}
        foreach (k,v in options) {
            if (["public","authenticated","permissions","authorize","bodyBytes","handlerMs"].find(k)!=null)
                route[k]<-v
            else if (k=="allow" && typeof v=="array" && v.len() && v.len()<=64) {
                site.allow=[]
                foreach (cidr in v) {
                    if (typeof cidr!="string" || cidr.find("/")==null) throw "expected an IP prefix"
                    site.allow.append(Gio.InetAddressMask.new_from_string(cidr))
                }
            }
            else if (k=="security" && typeof v=="table") {
                local browser=clone v
                browser.allowRawCookies<-true
                site.browser=Browser(browser)
            }
            else if (k=="rates" && typeof v=="table") {
                foreach (field,_ in v) if (["requests","requestsPerIp","maxPeers","idleMs"].find(field)==null)
                    throw "expected request rate limits"
                site.rates=S.RateLimiter(v)
            }
            else if ((k=="preserveHost" || k=="cookies" || k=="compression" || k=="webSockets") && typeof v=="bool") site[k]=v
            else if (k=="healthMs" && typeof v=="integer" && v>=1000 && v<=3600000) site.healthMs=v
            else if (k=="pool" && typeof v=="integer" && v>=0 && v<=8) site.pool=v
            else throw "invalid proxy option"
        }
        site.policy<-S.RoutePolicy(route,limits)
        if (!site.policy.access.declared) throw "missing route access policy"
        return site
    }

    S.ReverseProxy <- class {
        front=null
        bindings=null
        constructor(limits={},rates={},security={}) {
            local options=clone security
            options.allowRawCookies<-true
            front=Front(limits,rates,options)
            front.browser=Browser(options)
            bindings={}
        }
        function proxy_host(name,url,options) {
            local urls=typeof url=="array"?url:[url]
            if (!urls.len() || urls.len()>8) throw "expected one to eight origins"
            local origins=[]
            foreach (item in urls) origins.append(originFor(item))
            local site=registerHost(name,options)
            if (!("preserveHost" in options)) site.preserveHost=name.tolower()!="localhost"
            site.origins=origins
            return this
        }
        function registerHost(name,options) {
            if (front.services.len() || front.stopping) throw "register hosts before listening"
            try {S.authority(name)} catch (_) {throw "invalid proxy host"}
            name=name.tolower()
            if (name.find(":")!=null || name.slice(-1)=="." || name in bindings)
                throw "expected a unique host without a port"
            local site=optionsFor(options,front.limits)
            local client=Gio.SocketClient.new()
            client.set_enable_proxy(false)
            local owner=this
            bindings[name]<-{policy=site.policy,site=site,handler=function(req,res) {
                return owner.forward(client,site,req,res)
            }}
            return site
        }
        function authenticate(fn) {front.authenticate(fn);return this}
        function rate_limit(method,path,policy) {front.rate_limit(method,path,policy);return this}
        function listen_https(port,options,host="127.0.0.1") {
            if (front.services.len() || !bindings.len()) throw "expected one listener with registered hosts"
            foreach (_,route in bindings) route.policy.check(front.provider,false)
            // A wildcard bind requires an explicit host list. For an ephemeral
            // port, replace it synchronously before entering the main loop.
            front.mapHosts(bindings,port?port:443)
            local bound=front.listen_https(port,options,host)
            if (!port) front.mapHosts(bindings,bound)
            if (front.probes.len()) front.monitor()
            return bound
        }
        function run() {front.run()}
        function stop() {front.stop()}

        async function forward(client,site,req,res) {
            local timer=null, upstream=null, pending=null, origin=null, policy=site.policy
            local encoding="identity"
            if (site.compression && "accept-encoding" in req.headers)
                foreach (part in split(req.headers["accept-encoding"],","))
                    if (S.trim(part).tolower()=="gzip") encoding="gzip"
            // One deadline covers connect, request writes and response headers.
            // Reserve time for a 504 before the outer handler deadline.
            timer=sqgi.timeout_add(max(1,policy.handlerMs*9/10),function() {
                timer=null
                if (upstream) upstream.abort()
                else if (pending) pending.cancel("upstream connect timeout")
                return false
            })
            local reply
            try {
                // Round robin with a short passive health cooldown. Failover
                // is confined to establishing a connection, before any bytes.
                local count=site.origins.len(), first=site.cursor
                site.cursor=(first+1)%count
                for (local i=0;i<count && !upstream && timer!=null;++i) {
                    origin=site.origins[(first+i)%count]
                    if (count>1 && origin.retryAt>GLib.get_monotonic_time()) continue
                    while (origin.idle.len() && !upstream) {
                        local idle=origin.idle.pop()
                        --idleCount
                        idle.onAbort=null
                        idle.disarm()
                        if (clean(idle)) upstream=idle
                        else {idle.abort();origin.preferReuse=false}
                    }
                    // Bound the queue by the configured pool size and spend
                    // at most a tenth of the original handler budget waiting.
                    if (!upstream && origin.preferReuse && origin.waiting.len()<site.pool &&
                        policy.handlerMs>=10*handoffMs) {
                        upstream=await waitForReturn(origin)
                        if (timer==null || req.cancelled) throw "expired"
                        // A peer may close or send more bytes before we resume.
                        if (upstream && !clean(upstream)) {upstream.abort();upstream=null}
                    }
                    if (!upstream) {
                        try {
                            pending=client.connect_async(origin.address)
                            local raw=await pending
                            upstream=Upstream(raw,front.limits)
                        } catch (_) {origin.retryAt=GLib.get_monotonic_time()+2000000}
                    }
                }
                if (!upstream) throw "no healthy upstream"
                if (timer==null || req.cancelled) throw "expired"
                await upstream.send(requestHead(req,site,origin,encoding))
                if (req.body.len()) await upstream.send(req.body)
                local head=await upstream.readResponse()
                reply=response(head,origin,req,res,site,encoding)
            } catch (_) {
                if (upstream) upstream.abort()
                if (timer==null) S.fail(504)
                sqgi.source_remove(timer)
                S.fail(502)
            }
            sqgi.source_remove(timer)
            if (reply.empty || req.method=="HEAD" || reply.length==0) {
                upstream.abort()
                if (!reply.empty) {
                    if (req.method=="HEAD") res.stream(function(write){},reply.mime,reply.length)
                    else res.bytes("",reply.mime)
                }
                return
            }
            // The header read can already contain the entire fixed-length
            // body. Use the normal byte response and return the socket now.
            // Never wait for more bytes or buffer beyond one output block.
            if (reply.length!=null && reply.length==upstream.buffered.len()-upstream.offset &&
                reply.length<=upstream.blockSize()) {
                local body=upstream.buffered.slice(upstream.offset)
                upstream.offset+=reply.length
                release(origin,upstream,site,reply)
                res.bytes(body,reply.mime)
                return
            }
            // The exchange owns the socket until the producer actually starts.
            local charge=res.charge
            charge.pendingStream=upstream
            upstream.arm(front.limits.writeMs)
            res.stream(async function(write) {
                charge.pendingStream=null
                try {await upstream.pump(reply,write)}
                catch (err) {upstream.abort();throw err}
                release(origin,upstream,site,reply)
            },reply.mime,reply.length)
        }
    }
    if ("inline_async" in sqgi)
        S.ReverseProxy.forward <- sqgi.inline_async(S.ReverseProxy.forward)
}
