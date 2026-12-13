// HTTP/2 and HTTP/3 share the application dispatcher. The optional native
// codecs own compression, framing, stream IDs and transport flow control.
return function(S) {
    local GLib=import("GLib"), Gio=import("Gio")
    S.Mux <- class {
        codec=null
        server=null
        conn=null
        flushing=false
        stopped=false
        pending=0
        waiting=null
        listenerHosts=null
        socket=null
        watch=null
        timer=null
        constructor(owner,session,stream=null) {
            if (!session) throw "protocol backend unavailable"
            if (owner.codecBudget && !session.set_budget(owner.codecBudget))
                throw "cannot attach codec budget"
            server=owner
            waiting={}
            codec=session
            conn=stream
            if (conn) listenerHosts=conn.listenerHosts
        }
        function finish() {
            if (stopped) return
            stopped=true
            if (timer!=null) {sqgi.source_remove(timer);timer=null}
            codec.close()
            local callbacks=clone waiting
            foreach (_,job in callbacks) job.cancel()
        }
        function stop() {
            if (stopped) return
            finish()
            if (watch!=null) sqgi.source_remove(watch)
            if (socket) socket.close()
            if (conn) conn.abort()
        }
        async function bounded(id,req,ms,charge,run) {
            if (stopped || (conn && conn.expired) || !codec.is_pending(id)) {
                req.cancelled=true
                S.fail(503)
            }
            local timeout=sqgi.Task(), source=null, deadline=GLib.get_monotonic_time()+ms*1000
            local state={download=false,complete=false,gate=null}
            local expire=function() {
                req.cancelled=true
                timeout.reject({httpError=503})
                if (state.gate) {
                    local gate=state.gate
                    state.gate=null
                    gate.reject("download cancelled")
                }
            }
            source=sqgi.timeout_add(ms,function() {
                source=null
                expire()
                return false
            })
            local cancel=function() {
                if (source==null) return
                sqgi.source_remove(source)
                source=null
                expire()
            }
            waiting[req]<-{id=id,cancel=cancel,state=state}
            try {await sqgi.race([charge.hold(run),timeout])}
            catch (e) {
                delete waiting[req]
                if (source!=null) sqgi.source_remove(source)
                throw e
            }
            delete waiting[req]
            if (source!=null) sqgi.source_remove(source)
            if (GLib.get_monotonic_time()>=deadline) req.cancelled=true
            if (req.cancelled) S.fail(503)
        }
        // Only wake producers after leaving the codec. Completing a task can
        // run Squirrel callbacks immediately and mutate the waiting table.
        function notifyDownloads() {
            local ready=[]
            foreach (_,job in waiting) {
                if (!job.state.download || job.state.complete) continue
                local credit=codec.download_state(job.id)
                if (credit<0) ready.append(job.cancel)
                else if (credit && job.state.gate) {
                    local gate=job.state.gate
                    job.state.gate=null
                    ready.append(@() gate.resolve(true))
                }
            }
            foreach (wake in ready) wake()
        }
        // Delay commitment until the first nonempty write. A producer that
        // fails before that point can still return a regular HTTP error.
        async function sendStream(id,req,res,charge,head) {
            local job=waiting[req].state, left=res.streamLength, mux=this
            local native=codec, owner=server, busy=false, closed=false, chunks=0
            local fixed=res.download
            local write=async function(data) {
                if (busy || closed || req.cancelled || typeof data!="string" ||
                    (left!=null && data.len()>left) || data.len()>owner.limits.responseBytes)
                    throw "invalid stream chunk"
                if (!data.len()) return
                if (!fixed && ++chunks>owner.limits.chunks) throw "stream too large"
                busy=true
                charge.output(data.len())
                owner.rates.payload(charge.ip,"download",data.len())
                if (!job.download) {
                    local started=fixed?native.begin_download(id,head,left):native.begin_stream(id,head)
                    if (!started) S.fail(503)
                    job.download=true
                }
                if (!native.write_download(id,GLib.Bytes.new(data))) S.fail(503)
                if (left!=null) left-=data.len()
                if (fixed && !left) job.complete=true
                else {
                    await mux.flush()
                    if (closed || req.cancelled) throw "stream closed"
                    if (native.download_state(id)==0) {
                        job.gate=sqgi.Task()
                        await job.gate
                    }
                    if (req.cancelled || native.download_state(id)!=1) throw "stream closed"
                }
                charge.output(0)
                busy=false
            }
            try {
                await res.producer(write)
                closed=true
                if (busy || left) throw "incomplete stream"
                if (job.download && !fixed) {
                    if (req.cancelled || !native.finish_stream(id)) S.fail(503)
                    job.complete=true
                }
            } catch (e) {
                closed=true
                if (job.gate) job.gate.reject("stream interrupted")
                throw e
            }
        }
        async function flush() {
            if (flushing || stopped) return
            if (!conn) {codec.step(false); notifyDownloads(); return}
            flushing=true
            try {
                while (!conn.expired) {
                    local b=codec.output()
                    if (!b) break
                    await conn.send(b.get_data())
                }
            } catch (e) {flushing=false; throw e}
            flushing=false
            notifyDownloads()
        }
        async function dispatch(id) {
            local lim=server.limits, head=null, body=""
            local charge=S.BodyCharge(server), res=S.Response(true,charge), failure=null
            local requestId=GLib.uuid_string_random()
            ++pending
            try {
                local req=S.parseHead(split(codec.head(id),"\n"),lim)
                req.requestId<-requestId
                req.secure<-true
                req.version=conn?"HTTP/2":"HTTP/3"
                local plan=server.admit(req,conn?conn.peer:S.peerKey(codec.peer_ip(id)),listenerHosts)
                local headOnly=req.method=="HEAD"
                charge.ip=req.peerIp
                local size=codec.body_size(id)
                if ("content-length" in req.headers && req.length!=size) S.fail()
                if (size>plan.bodyBytes) S.fail(413)
                local owner=server
                if (plan.preflight) {
                    if (size) S.fail()
                    res.status(204)
                } else {
                    charge.reserve(size)
                    req.body=codec.take_body(id).get_data()
                    if (req.body==null) req.body=""
                    local deadline=GLib.get_monotonic_time()+plan.handlerMs*1000
                    await bounded(id,req,plan.handlerMs,charge,@() owner.dispatch(req,res,plan.choice,deadline))
                }
                charge.output(res.body.len())
                plan.policy.apply(res,plan)
                if (conn && conn.altSvc) res.header("Alt-Svc",conn.altSvc)
                head=S.serialize(res,"HTTP/1.1",true,lim,true)
                if (res.producer && !headOnly) {
                    local mux=this
                    await bounded(id,req,lim.writeMs,charge,@() owner.withProducer(charge.ip,
                        @() mux.sendStream(id,req,res,charge,head)))
                } else if (!headOnly) {
                    server.rates.payload(charge.ip,"download",res.body.len())
                    body=res.body
                }
            } catch (e) {
                if (res.producer && !stopped && !codec.is_pending(id)) codec.cancel_download(id)
                failure=e;head=null;body=""
            }
            charge.release()
            // The peer may refill a stream as soon as its reply is visible,
            // before flush or a Task completion callback gets another turn.
            // Queued bytes remain charged separately by the codec.
            --pending
            if (!stopped && (!conn || !conn.expired) && !codec.is_pending(id)) {
                if (res.producer) await flush()
                return
            }
            if (!stopped && (!conn || !conn.expired)) {
                if (head==null) head=server.errorHead(S.errorCode(failure),failure,true,true)
                // Preserve the baseline error policy and avoid a GI copy
                // when admission into the native response queue would fail.
                if (server.codecBudget && body.len()>lim.codecBytes-server.codecBudget.used()) {
                    head=server.errorHead(503,null,true,true)
                    body=""
                }
                local status=head.slice(9,12).tointeger()
                if (status>=400) server.audit.record(conn?"h2":"h3",status,requestId)
                codec.respond(id,head,GLib.Bytes.new(body))
                // No Squirrel copy needs to survive transport backpressure.
                body=null
                res=null
                await flush()
            }
        }
        function drain() {
            local mux=this
            // A reset or expired QUIC peer can remove a single stream while
            // its application code is suspended. Leave siblings undisturbed.
            local gone=[]
            notifyDownloads()
            foreach (_,job in waiting) if (!job.state.download && !codec.is_pending(job.id)) gone.append(job)
            foreach (job in gone) job.cancel()
            while (!stopped) {
                local id=codec.next()
                if (id<0) break
                if (pending>=server.limits.streams) {
                    server.audit.record(conn?"h2":"h3",503)
                    codec.respond(id,server.errorHead(503,null,true,true),GLib.Bytes.new(""))
                    continue
                }
                dispatch(id).then(function(_) {},function(e) {
                    if (mux.conn) mux.stop()
                    if (mux.server.onError) mux.server.onError(e)
                })
            }
        }
        function expireStreams() {
            local n=codec.expire(server.limits.bodyMs,server.limits.writeMs)
            for (local i=0;i<n;++i) server.audit.record(conn?"h2":"h3",408)
            return n
        }
        async function serve() {
            local release=conn.onAbort, mux=this
            conn.onAbort=function() {
                mux.finish()
                if (release) release()
            }
            timer=sqgi.timeout_add(50,function() {
                if (mux.expireStreams())
                    mux.flush().catch(function(_) {mux.stop()})
                return !mux.stopped
            })
            try {await readLoop()}
            catch (e) {finish();throw e}
            finish()
        }
        async function readLoop() {
            conn.arm(server.limits.idleMs)
            await flush()
            while (!stopped && !server.stopping) {
                local data
                try {data=await conn.readBlock()}
                catch (e) {if (conn.expired) return;throw e}
                if (stopped || conn.expired || server.stopping) break
                if (!data.get_size() || !codec.feed(data)) break
                drain()
                await flush()
            }
        }
        function startUDP(sock) {
            local mux=this
            socket=sock
            watch=sqgi.socket_add_watch(sock,GLib.IOCondition.in,function(s,condition) {
                mux.codec.step(true)
                mux.drain()
                return true
            })
            timer=sqgi.timeout_add(10,function() {
                mux.expireStreams()
                mux.codec.step(false)
                mux.drain()
                return true
            })
        }
    }
    // Per-stream input admission must run while the native codec still
    // owns the upload. HTTP/2 has one address, QUIC supplies it per peer.
    S.attachAdmission <- function(server,session,tcpIp=null) {
        if (!session) throw "protocol backend unavailable"
        local pool=server.readers, audit=server.audit
        local peer=@(ip) tcpIp==null?S.peerKey(ip):tcpIp
        session.connect("admit-upload",function(ip) {
            local denied=pool.acquire(peer(ip))
            if (denied) audit.record(tcpIp==null?"h3":"h2",denied)
            return !denied
        })
        session.connect("release-upload",function(ip){pool.release(peer(ip))})
        if (!session.enable_admission(server.limits.handshakeMs))
            throw "cannot enable stream admission"
    }
    S.startH3 <- function(server,port,host,options) {
        local M=import("SqMux","1.0")
        local lim=server.limits
        local addr=Gio.InetAddress.new_from_string(host)
        local sock=Gio.Socket.new(addr.get_family(),Gio.SocketType.datagram,Gio.SocketProtocol.udp)
        sock.set_blocking(false)
        sock.bind(Gio.InetSocketAddress.new(addr,port),false)
        local session=M.Session.new_http3(sock,options.certificate,options.private_key,
            lim.headerBytes,lim.headers,lim.bodyBytes,lim.streams,lim.connections,lim.idleMs)
        local mux=S.Mux(server,session)
        mux.listenerHosts=server.listenerHosts(addr,port,true)
        S.attachAdmission(server,session)
        local limiter=server.rates, handshakes=server.handshakes
        session.connect("admit-peer",function(ip){return server.admitPeer(S.peerKey(ip),true)})
        session.connect("handshake-done",function(ip){handshakes.release(S.peerKey(ip))})
        session.connect("release-peer",function(ip){limiter.close(S.peerKey(ip))})
        mux.startUDP(sock)
        return mux
    }
}
