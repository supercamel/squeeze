return function(S) {
    local Gio=import("Gio"), GLib=import("GLib")
    local validateOptions=function(options,types) {
        if (typeof options!="table") throw "expected an options table"
        foreach (k,v in options)
            if (!(k in types) || typeof v!=types[k]) throw "invalid option: "+k
    }
    local checkString=function(value) {
        if (typeof value!="string" || !value.len()) throw "expected nonempty string"
        foreach (c in value) if (!c) throw "embedded NUL in configuration"
    }
    // Open a trusted local file once during setup. The returned reader
    // never resolves a path during a request, even after a read failure.
    local OpenFile=class {
        input=null
        cap=0
        size=0
        pending=null
        closing=false
        constructor(path,maxBytes) {
            cap=maxBytes
            local file=Gio.File.new_for_path(path)
            local keys="standard::type,standard::size,standard::is-symlink,id::file"
            try {
                local before=file.query_info(keys,Gio.FileQueryInfoFlags.nofollow_symlinks,null)
                if (before.get_file_type()!=Gio.FileType.regular || before.get_is_symlink())
                    throw "expected a regular file"
                input=file.read(null)
                local opened=input.query_info(keys,null)
                if (opened.get_file_type()!=Gio.FileType.regular || !input.can_seek() ||
                    opened.get_size()>cap) throw "unexpected file"
                size=opened.get_size()
                // On Windows GIO can report different volume IDs for the
                // handle and pathname. Compare two pathname observations
                // there. The configured file and its directory must be trusted.
                local check=GLib.DIR_SEPARATOR_S=="\\"?
                    file.query_info(keys,Gio.FileQueryInfoFlags.nofollow_symlinks,null):opened
                if (check.get_file_type()!=Gio.FileType.regular ||
                    before.get_attribute_string("id::file")!=check.get_attribute_string("id::file"))
                    throw "file changed during startup"
            } catch (_) {
                close()
                throw "cannot preopen a regular file within the configured limit"
            }
        }
        async function load() {
            if (!input.seek(0,GLib.SeekType.set,null)) throw "seek failed"
            local parts=[], remaining=cap
            while (true) {
                // Check the limit again on every read, including after growth.
                local chunk=await input.read_bytes_async(min(65536,remaining+1),0)
                local n=chunk.get_size()
                if (!n) return S.concat(parts)
                if (n>remaining) throw "file exceeds limit"
                remaining-=n
                parts.append(chunk.get_data())
            }
        }
        async function read() {
            if (closing) S.fail(503)
            // Share one in-flight read so requests cannot interleave seeks.
            if (!pending) pending=load()
            local current=pending, data=null
            try {data=await current} catch (_) {}
            if (pending==current) {
                pending=null
                if (closing) close()
            }
            if (data==null) S.fail(503)
            return data
        }
        function close() {
            closing=true
            if (!pending && input) {
                try {input.close(null)} catch (_) {}
                input=null
            }
        }
    }
    // One descriptor per immutable file. Serialize each seek/read pair, never
    // a network write. Every producer keeps its own logical offset.
    local Download=class extends OpenFile {
        async function piece(req,offset,count) {
            local prior=pending, turn=sqgi.Task(), data=null
            pending=turn
            if (prior) await prior
            try {
                if (!closing && !req.cancelled && input.seek(offset,GLib.SeekType.set,null)) {
                    local chunk=await input.read_bytes_async(count,0)
                    if (chunk.get_size()) data=chunk.get_data()
                }
            } catch (_) {}
            if (pending==turn) {
                pending=null
                if (closing) close()
            }
            turn.resolve(null)
            if (data==null || req.cancelled) throw "download interrupted"
            return data
        }
        function serve(req,res,width) {
            if (closing) S.fail(503)
            local start=0, length=size, h=req.headers, file=this
            res.header("Accept-Ranges","bytes")
            // No validator is promised. An If-Range requires a full response.
            if (req.method=="GET" && "range" in h && !("if-range" in h)) {
                local r
                try {r=S.byteRange(h.range,size)}
                catch (_) {return res.status(416).header("Content-Range","bytes */"+size)}
                if (r) {
                    start=r[0]
                    length=r[1]-start+1
                    res.status(206).header("Content-Range","bytes "+start+"-"+r[1]+"/"+size)
                }
            }
            return res.stream(async function(write) {
                local pos=start, left=length
                while (left) {
                    local data=await file.piece(req,pos,min(width,left))
                    await write(data)
                    pos+=data.len()
                    left-=data.len()
                }
            },"application/octet-stream",length)
        }
    }
    // Startup only. Never put file contents on the supervisor's pipe.
    S.readSecret <- function(path) {
        local source=OpenFile(path,4096), parts=[], left=4096
        try {
            while (true) {
                local chunk=source.input.read_bytes(left+1,null), n=chunk.get_size()
                if (!n) break
                if (n>left) throw "oversize secret"
                parts.append(chunk.get_data())
                left-=n
            }
        } catch (_) {source.close();throw "cannot load application secret"}
        source.close()
        if (!parts.len()) throw "empty application secret"
        return S.concat(parts)
    }
    local matchParts=function(a,b) {
        if (a.len()!=b.len()) return null
        local params={}
        foreach (i,part in a) {
            if (part.len() && part[0]==58) {
                if (!b[i].len()) return null
                params[part.slice(1)]<-b[i]
            } else if (part!=b[i]) return null
        }
        return params
    }
    local matchPath=function(pattern,path) {
        if (pattern.find(":")==null) return pattern==path?{}:null
        if ((pattern.slice(-1)=="/")!=(path.slice(-1)=="/")) return null
        return matchParts(split(pattern,"/"),split(path,"/"))
    }
    // The transport and a suspended application task can both hold a body.
    // The last owner returns the bytes, including after a deadline.
    S.BodyCharge <- class {
        server=null
        bytes=0
        buffered=0
        // Close a prepared stream even if admission or response headers
        // fail before its producer starts. Applies to HTTP/1 and HTTP/2.
        pendingStream=null
        owners=1
        ip=null
        constructor(owner,peer=null) {server=owner;ip=peer}
        function reserve(n) {
            if (n<0 || !owners) throw "invalid body charge"
            if (n>server.limits.requestBytes-server.requestBytes) S.fail(503)
            if (!n) return
            if (ip!=null) {
                local used=ip in server.uploads?server.uploads[ip]:0
                if (n>server.limits.requestBytesPerIp-used) S.fail(429)
                server.rates.payload(ip,"upload",n)
                server.uploads[ip]<-used+n
            }
            server.requestBytes+=n
            bytes+=n
        }
        // Replace this exchange's reservation atomically. A failed increase
        // leaves the previous reservation intact until the last owner exits.
        function output(n) {
            if (!owners || n<0) throw "invalid output charge"
            local delta=n-buffered
            if (!delta) return
            if (n>server.limits.responseBytes) throw "invalid response"
            if (delta>server.limits.outputBytes-server.outputBytes) S.fail(503)
            if (ip!=null) {
                local used=ip in server.downloads?server.downloads[ip]:0
                if (delta>server.limits.outputBytesPerIp-used) S.fail(429)
                if (used+delta) server.downloads[ip]<-used+delta
                else delete server.downloads[ip]
            }
            server.outputBytes+=delta
            buffered=n
        }
        function release() {
            if (!owners) throw "body already released"
            if (owners==1) {
                if (pendingStream) {pendingStream.abort();pendingStream=null}
                output(0)
                if (ip!=null && bytes && (server.uploads[ip]-=bytes)==0) delete server.uploads[ip]
                server.requestBytes-=bytes
                server=null
            }
            --owners
        }
        async function hold(run) {
            ++owners
            try {await run()}
            catch (e) {release();throw e}
            release()
        }
    }
    S.Server <- class {
        limits=null
        routes=null
        literals=null
        patterns=null
        sockets=null
        hooks=null
        services=null
        files=null
        active=null
        loop=null
        stopping=false
        shutdownTimer=null
        handlerPeers=null
        wsPeers=null
        sessions=0
        handlers=0
        requestBytes=0
        outputBytes=0
        uploads=null
        downloads=null
        codecBudget=null
        handshakes=null
        readers=null
        writers=null
        hosts=null
        rates=null
        browser=null
        audit=null
        onError=null
        provider=null
        strict=true
        requireManaged=true
        managed=false
        loopbackHosts=false
        secrets=null
        upstreams=null
        function take_secret(name) {
            if (!secrets || !(name in secrets)) throw "unavailable application secret"
            local value=secrets[name]
            delete secrets[name]
            return value
        }
        function upstream(name) {
            if (!upstreams || !(name in upstreams)) throw "unknown upstream"
            return upstreams[name]
        }
        defaultSecurity=true
        function configure() {
            if (strict && services.len()) throw "production configuration is closed"
        }
        function production() {
            if (services.len()) throw "production must precede listening"
            strict=true
            requireManaged=true
            return this
        }
        function authenticate(fn) {
            configure()
            if (typeof fn!="function") throw "invalid authentication provider"
            provider=fn
            return this
        }
        constructor(options={},rateOptions={},securityOptions={}) {
            limits=S.limits(options)
            handshakes=S.Slots(limits.handshakes,limits.handshakesPerIp)
            readers=S.Slots(limits.bodyReaders,limits.bodyReadersPerIp)
            writers=S.Slots(limits.producers,limits.producersPerIp)
            audit=S.Audit(limits)
            rates=S.RateLimiter(rateOptions)
            services=[]
            security(securityOptions)
            routes=[]
            literals={}
            patterns=[]
            sockets={}
            hooks=[]
            files=[]
            active={}
            uploads={}
            downloads={}
            handlerPeers={}
            wsPeers={}
            loop=GLib.MainLoop.new(null,false)
        }
        function open_file(path,maxBytes) {
            checkString(path)
            if (stopping || services.len() || typeof maxBytes!="integer" || maxBytes<1 ||
                maxBytes>limits.responseBytes)
                throw "invalid file configuration"
            local source=OpenFile(path,maxBytes)
            files.append(source)
            return source
        }
        function open_download(path,maxBytes) {
            checkString(path)
            if (stopping || services.len() || typeof maxBytes!="integer" || maxBytes<1 ||
                maxBytes>1073741824) throw "invalid file configuration"
            local source=Download(path,maxBytes)
            local width=min(32768,min(limits.responseBytes,min(limits.outputBytes,limits.outputBytesPerIp)))
            width=min(width,limits.codecBytes)
            files.append(source)
            return @(req,res) source.serve(req,res,width)
        }
        getFallback=null
        function get_fallback(options,handler) {
            if (getFallback) throw "duplicate GET fallback"
            // A GET never has an asterisk-form target. Keep the route in the
            // ordinary list for startup access checks and admission policy.
            route("GET","*",options,handler)
            getFallback=literals["*"].pop()
            return this
        }
        function route(method,path,options,handler=null) {
            configure()
            if (handler==null) {handler=options;options={}}
            if (typeof handler!="function") throw "invalid route handler"
            if (!S.token(method) || !path.len()) throw "invalid route"
            local policy=S.RoutePolicy(options,limits)
            if (strict && (method=="GET" || method=="HEAD") &&
                !("bodyBytes" in options) && !policy.json) policy.bodyBytes=0
            if (policy.downloadBytes && (method!="GET" || policy.bodyBytes))
                throw "downloads require GET and bodyBytes=0"
            local route={method=method,path=path,handler=handler,policy=policy,position=routes.len()}
            // SQGI exposes async closures as native functions without arity.
            // Explicit req/res handlers always own the response.
            local info=handler.getinfos()
            if (!info.native && !info.varargs && info.parameters.len()==2)
                route.returnsValue<-true
            if (path.find(":")==null) {
                if (!(path in literals)) literals[path]<-[]
                literals[path].append(route)
            } else {
                // split() omits the final empty segment.
                route.parts<-split(path,"/")
                route.slash<-path.slice(-1)=="/"
                patterns.append(route)
            }
            routes.append(route)
            return this
        }
        function get(path,options,handler=null) {return route("GET",path,options,handler)}
        function post(path,options,handler=null) {return route("POST",path,options,handler)}
        function group(prefix,options={}) {
            configure()
            return S.RouteGroup(this,prefix,options)
        }
        function use(fn) {configure();hooks.append(fn); return this}
        function rate_limit(method,path,policy) {
            configure()
            if (!S.token(method) || typeof path!="string" || !path.len() || (path[0]!=47 && path!="*"))
                throw "invalid rate route"
            rates.rule(method,path,policy)
            return this
        }
        function _get(key) {
            if (key=="producers") return writers.used
            throw null
        }
        function work_stats() {
            return {handshakes=handshakes.stats(),bodyReaders=readers.stats(),producers=writers.stats()}
        }
        function security_events() {return audit.drain()}
        function security_stats() {return audit.stats()}
        function buffer_stats() {
            return {requestBytes=requestBytes,outputBytes=outputBytes,
                    uploadPeers=uploads.len(),downloadPeers=downloads.len(),
                    codecBytes=codecBudget?codecBudget.used():0}
        }
        function rate_stats() {return rates.stats()}
        function security(options={}) {
            configure()
            local policy=S.Security(options)
            // Reject configurations whose baseline headers alone exceed the
            // server's response limits, before replacing the active policy.
            local probe=S.Response(true)
            policy.apply(probe,{secure=true,origin=null,preflight=false})
            S.serialize(probe,"HTTP/1.1",false,limits)
            browser=policy
            defaultSecurity=!options.len()
            return this
        }
        function inspectBrowser(req) {return browser.inspect(req)}
        function admit(req,ip,listenerHosts=null) {
            req.peerIp<-ip
            rates.request(ip,req,matchPath)
            checkHost(req,listenerHosts)
            local plan=inspectBrowser(req)
            plan.handshake<-null
            plan.recheck<-null
            if (req.upgrade && req.path in sockets) {
                local route=sockets[req.path]
                if (route.requireTLS && !req.secure) S.fail(403)
                local grant=route.access.admit(provider,req,{})
                if (grant) plan.recheck=grant.recheck
                plan.handshake=S.handshake(req,route)
            }
            plan.choice<-null
            plan.bodyBytes<-limits.bodyBytes
            plan.handlerMs<-limits.handlerMs
            if (!req.upgrade && !plan.preflight) {
                plan.choice=selectRoute(req)
                if (plan.choice.route) {
                    local policy=plan.choice.route.policy
                    local grant=policy.access.admit(provider,req,plan.choice.params)
                    if (grant) {
                        plan.cacheable=false
                        plan.choice.recheck<-grant.recheck
                    }
                    plan.choice.grants<-grant?grant.grants:{}
                    policy.inspect(req)
                    plan.bodyBytes=policy.bodyBytes
                    plan.handlerMs=policy.handlerMs
                }
            }
            return plan
        }
        function errorHead(status,err,tls,multiplexed) {
            local extra=status==426 && !multiplexed?
                "Sec-WebSocket-Version: 13\r\nUpgrade: websocket\r\n":S.retryHeader(err)
            local reason=multiplexed || !(status in S.reason)?"Error":S.reason[status]
            local start="HTTP/1.1 "+status+" "+reason+"\r\n"+extra
            local end="Content-Length: 0\r\n"+(multiplexed?"":"Connection: close\r\n")+"\r\n"
            // Error responses never reuse application cookies or CORS grants.
            local clean=S.Response(tls), block=""
            browser.apply(clean,{secure=tls,origin=null,preflight=false})
            foreach (pair in clean.headers) block+=pair[0]+": "+pair[1]+"\r\n"
            if (start.len()+block.len()+end.len()<=limits.headerBytes) start+=block
            else start+="Cache-Control: no-store\r\n"
            return start+end
        }
        function allow_hosts(names) {
            configure()
            if (typeof names!="array" || !names.len()) throw "expected a nonempty host list"
            local allowed={}
            foreach (name in names) {
                try {S.authority(name)} catch (_) {throw "invalid host"}
                allowed[name.tolower()]<-true
            }
            hosts=allowed
            loopbackHosts=false
            return this
        }
        // Resolve the exact authority at bind time, including ephemeral ports.
        function allow_loopback() {
            configure()
            hosts=null
            loopbackHosts=true
            return this
        }
        function listenerHosts(ip,port,tls) {
            local name=ip.to_string()
            if (ip.get_family()==Gio.SocketFamily.ipv6) name="["+name+"]"
            local names=[name], allowed={}
            if (ip.get_is_loopback()) names.append("localhost")
            foreach (host in names) {
                allowed[host+":"+port]<-true
                if (port==(tls?443:80)) allowed[host]<-true
            }
            return allowed
        }
        function checkHost(req,listenerHosts=null) {
            // Only HTTP/1.0 can omit Host. An explicit allowlist always
            // requires it, even when there is only one possible authority.
            if (loopbackHosts && !listenerHosts) S.fail(421)
            if (!("host" in req.headers) && hosts==null && !loopbackHosts) return
            local allowed=hosts==null?listenerHosts:hosts
            if (allowed!=null && (!("host" in req.headers) ||
                !(req.headers.host.tolower() in allowed))) S.fail(421)
        }
        function websocket(path,handler,options={}) {
            configure()
            if (typeof handler=="table" && typeof options=="function") {
                local swap=handler
                handler=options
                options=swap
            }
            if (typeof handler!="function") throw "invalid WebSocket handler"
            validateOptions(options,{origins="array",protocols="array",requireOrigin="bool",requireTLS="bool",
                public="bool",authenticated="bool",permissions="array",authorize="function"})
            local protocols="protocols" in options?options.protocols:[]
            local origins="origins" in options?options.origins:[]
            foreach (p in protocols) if (!S.token(p)) throw "invalid subprotocol"
            foreach (origin in origins) {
                checkString(origin)
                local start=origin.find("https://")==0?8:origin.find("http://")==0?7:0
                if (!start) throw "invalid WebSocket origin"
                try {S.authority(origin.slice(start))} catch (_) {throw "invalid WebSocket origin"}
            }
            sockets[path]<-{
                handler=handler, protocols=clone protocols, origins=clone origins,access=S.Access(options),
                requireTLS="requireTLS" in options && options.requireTLS,
                sameOrigin=!("origins" in options),
                requireOrigin=!("requireOrigin" in options) || options.requireOrigin
            }
            return this
        }
        // A timed-out handler may still hold application resources. Count it
        // until its Task settles, even when the socket has already closed.
        async function dispatch(req,res,choice=null,deadline=null) {
            if (handlers>=limits.handlers) S.fail(503)
            local ip="peerIp" in req?req.peerIp:null
            if (ip!=null && ip in handlerPeers && handlerPeers[ip]>=limits.handlersPerIp) S.fail(429)
            if (ip!=null) {
                if (!(ip in handlerPeers)) handlerPeers[ip]<-0
                ++handlerPeers[ip]
            }
            ++handlers
            local route
            try {
                res.strict=strict
                if (!req.upgrade && !choice) choice=selectRoute(req)
                if (choice && choice.route) {
                    if ("recheck" in choice && req.body.len() && !choice.recheck()) S.fail(403)
                    local policy=choice.route.policy
                    if (policy.output) {
                        local grants="grants" in choice?choice.grants:{}
                        res.project=@(value) policy.output(value,grants)
                    }
                    policy.decode(req)
                }
                route=await invoke(req,res,choice,deadline)
                res.checkPolicy(choice && choice.route?choice.route.policy.downloadBytes:null)
            }
            catch (e) {releaseHandler(ip); throw e}
            releaseHandler(ip)
            return route
        }
        function releaseHandler(ip) {
            --handlers
            if (ip!=null && --handlerPeers[ip]==0) delete handlerPeers[ip]
        }
        function reserveSocket(ip) {
            if (sessions>=limits.webSockets) S.fail(503)
            if (ip in wsPeers && wsPeers[ip]>=limits.webSocketsPerIp) S.fail(429)
            if (!(ip in wsPeers)) wsPeers[ip]<-0
            ++wsPeers[ip]
            ++sessions
        }
        function releaseSocket(ip) {
            --sessions
            if (--wsPeers[ip]==0) delete wsPeers[ip]
        }
        // Reserve before starting output. Keep the slot until application
        // code returns, even if the transport has already timed out.
        async function withProducer(ip,run) {
            local denied=writers.acquire(ip)
            if (denied) S.fail(denied)
            try {await run()}
            catch (e) {writers.release(ip);throw e}
            writers.release(ip)
        }
        function selectRoute(req) {
            // Merge by registration order so an earlier pattern can still win.
            // Only registered paths enter the index. Captures belong to one request.
            local exact=req.path in literals?literals[req.path]:null
            local count=exact?exact.len():0, i=0, j=0, parts=null, slash=false
            local fallback=null, allowed=[]
            while (i<count || j<patterns.len()) {
                local route, params
                if (i<count && (j==patterns.len() || exact[i].position<patterns[j].position)) {
                    route=exact[i++]
                    params={}
                } else {
                    route=patterns[j++]
                    if (parts==null) {
                        parts=split(req.path,"/")
                        slash=req.path.slice(-1)=="/"
                    }
                    if (route.slash!=slash) continue
                    params=matchParts(route.parts,parts)
                    if (params==null) continue
                }
                if (route.method==req.method) return {route=route,params=params}
                if (allowed.find(route.method)==null) allowed.append(route.method)
                if (route.method=="GET" && allowed.find("HEAD")==null) allowed.append("HEAD")
                if (req.method=="HEAD" && route.method=="GET" && fallback==null)
                    fallback={route=route,params=params}
            }
            if (!fallback && !allowed.len() && getFallback) {
                if (req.method=="GET" || req.method=="HEAD") return {route=getFallback,params={}}
                allowed=["GET","HEAD"]
            }
            return fallback?fallback:{route=null,allowed=allowed}
        }
        function checkHandlerTime(req,deadline) {
            if (deadline!=null && GLib.get_monotonic_time()>=deadline) {
                req.cancelled=true
                S.fail(503)
            }
        }
        async function invoke(req,res,choice,deadline) {
            local upgrade=req.upgrade, path=req.path, method=req.method
            checkHandlerTime(req,deadline)
            foreach (hook in hooks) {
                local proceed=await hook(req,res)
                checkHandlerTime(req,deadline)
                if (proceed==false || req.cancelled) return null
            }
            if (upgrade) {
                if (!(path in sockets)) S.fail(404)
                return sockets[path]
            }
            if (choice.route) {
                if (hooks.len() && "recheck" in choice && !choice.recheck()) S.fail(403)
                req.params=choice.params
                if ("returnsValue" in choice.route) {
                    local value=await choice.route.handler(req)
                    if (choice.route.policy.output) res.json(value)
                    else if (typeof value=="string") res.text(value)
                    else throw "return a string or declare an output schema"
                } else await choice.route.handler(req,res)
            } else if (choice.allowed.len()) {
                local allowed=choice.allowed
                if (allowed.find("OPTIONS")==null) allowed.append("OPTIONS")
                res.header("Allow",GLib.strjoinv(", ",allowed))
                if (method=="OPTIONS") res.status(204)
                else res.status(405).text("Method Not Allowed")
            } else res.status(404).text("Not Found")
            return null
        }
        async function exchange(conn,req,keep,plan,charge) {
            // Hooks and handlers can annotate req. Wire framing belongs to
            // the original request, even across asynchronous callbacks.
            local wire={method=req.method,version=req.version}
            local res=S.Response(req.secure,charge)
            conn.request=req
            local wsRoute=null
            if (plan.preflight) res.status(204)
            else wsRoute=await dispatch(req,res,plan.choice,conn.deadline)
            conn.checkTime()
            if (wsRoute) {
                if (plan.recheck && !plan.recheck()) S.fail(403)
                local head=plan.handshake
                if (!head) S.fail()
                local ip=conn.peer
                reserveSocket(ip)
                try {
                    conn.committed=true
                    conn.arm(limits.writeMs)
                    await conn.send(head)
                    local ws=S.WebSocket(conn,rates,plan.recheck)
                    conn.arm(limits.idleMs)
                    await wsRoute.handler(ws,req)
                    await ws.close()
                } catch (e) {
                    releaseSocket(ip)
                    if (typeof e=="table" && "wsError" in e) return false
                    throw e
                }
                releaseSocket(ip)
                return false
            }
            plan.policy.apply(res,plan)
            if (conn.altSvc) res.header("Alt-Svc",conn.altSvc)
            keep=keep && !stopping
            if (res.producer && wire.method!="HEAD")
                await withProducer(conn.peer,@() conn.reply(wire,res,keep,rates))
            else await conn.reply(wire,res,keep,rates)
            if (res.code>=400) audit.record("http1",res.code,conn.requestId)
            conn.request=null
            return keep
        }
        async function serve(conn,cert) {
            if (cert) {
                conn.arm(limits.handshakeMs)
                if ("select" in cert) cert=await cert.select(conn)
                conn.altSvc=cert.altSvc
                conn.attach(Gio.TlsServerConnection.new(conn.raw,cert.pem))
                conn.io.set_advertised_protocols(cert.h2?["h2","http/1.1"]:["http/1.1"])
                await conn.control(conn.io.handshake_async(0))
                finishHandshake(conn)
                if (!S.acceptsTLS(conn.io.get_protocol_version(),cert.minTls)) {
                    audit.record("tls",403)
                    conn.abort()
                    return
                }
                if (cert.h2 && conn.io.get_negotiated_protocol()=="h2") {
                    local codec=cert.h2.Session.new_http2(limits.headerBytes,limits.headers,
                        limits.bodyBytes,limits.streams)
                    S.attachAdmission(this,codec,conn.peer)
                    local mux=S.Mux(this,codec,conn)
                    await mux.serve()
                    return
                }
            }
            conn.audit=audit
            conn.ready=true
            for (local i=0; i<limits.requests && !stopping; ++i) {
                conn.committed=false
                conn.requestId=null
                conn.arm(limits.headerMs)
                conn.awaitingHead=true
                local req=await conn.readHead()
                conn.awaitingHead=false
                conn.checkTime()
                if (stopping) break
                conn.requestId=GLib.uuid_string_random()
                req.requestId<-conn.requestId
                req.secure<-cert!=null
                local plan=admit(req,conn.peer,conn.listenerHosts)
                local keep=req.keep && !req.upgrade && i+1<limits.requests && !stopping
                local charge=S.BodyCharge(this,conn.peer)
                try {
                    if (req.chunked || req.length) {
                        local denied=readers.acquire(conn.peer)
                        if (denied) S.fail(denied)
                        try {req.body=await conn.readBody(req,charge,plan.bodyBytes)}
                        catch (e) {readers.release(conn.peer);throw e}
                        readers.release(conn.peer)
                    }
                    if (stopping) keep=false
                    conn.arm(plan.handlerMs)
                    keep=await exchange(conn,req,keep,plan,charge)
                } catch (e) {charge.release();throw e}
                charge.release()
                if (!keep) break
            }
        }
        async function handle(conn,cert) {
            try {await serve(conn,cert)}
            catch (err) {
                if (conn in active && active[conn]) conn.abort()
                local status=500
                if (conn.deadline!=null && GLib.get_monotonic_time()>=conn.deadline) conn.timeout()
                if (conn.expired) status=0
                else if (typeof err=="table" && "httpError" in err) status=S.errorCode(err)
                else if (err=="eof" || typeof err=="instance") status=0
                else if (onError) {try {onError(err)} catch (_) {}}
                if (status && conn.ready) audit.record("http1",status,conn.requestId)
                if (status && !conn.committed && !conn.expired && conn.ready) {
                    try {
                        conn.arm(limits.writeMs)
                        await conn.send(errorHead(status,err,cert!=null,false))
                    } catch (_) {}
                }
            }
            try {
                if (!conn.expired) {
                    conn.arm(limits.writeMs)
                    local closing=conn.io.close_async(0)
                    // GIO can close a plain TCP socket before queueing its
                    // completion. Return its slot before the next accept,
                    // but still consume the result of the asynchronous close.
                    if (conn.io==conn.raw && conn.raw instanceof Gio.TcpConnection &&
                        !(conn.raw instanceof Gio.TcpWrapperConnection) &&
                        !conn.raw.get_graceful_disconnect() && conn.raw.get_socket().is_closed()) {
                        conn.abort()
                        await closing
                        return
                    }
                    await conn.control(closing)
                }
            } catch (_) {}
            conn.abort()
        }
        function admitPeer(ip,tls) {
            if (tls) {
                local denied=handshakes.acquire(ip)
                if (denied) {
                    ++rates.counts.connectionsRejected
                    ++rates.counts.handshakesRejected
                    audit.record("tls",denied)
                    return false
                }
            }
            if (rates.open(ip,tls)) return true
            if (tls) handshakes.release(ip)
            audit.record(tls?"tls":"tcp",429)
            return false
        }
        function finishHandshake(conn) {
            if (conn in active && active[conn]) {
                active[conn]=false
                handshakes.release(conn.peer)
            }
        }
        function release(conn) {
            if (conn in active) {
                finishHandshake(conn)
                rates.close(conn.peer)
                delete active[conn]
            }
            if (stopping && !active.len()) {
                if (shutdownTimer!=null) sqgi.source_remove(shutdownTimer)
                shutdownTimer=null
                finishStop()
            }
        }
        function accept(raw,cert,listenerHosts=null) {
            if (active.len()>=limits.connections || stopping) {
                audit.record("tcp",503)
                ++rates.counts.connectionsRejected
                raw.get_socket().close()
                return true
            }
            local ip
            try {ip=S.peerKey(raw.get_remote_address().get_address().to_string())}
            catch (_) {++rates.counts.connectionsRejected;raw.get_socket().close();return true}
            if (!admitPeer(ip,cert!=null)) {raw.get_socket().close();return true}
            local conn, server=this
            try {conn=S.Stream(raw,limits,ip)}
            catch (e) {
                if (cert) handshakes.release(ip)
                rates.close(ip)
                raw.get_socket().close()
                throw e
            }
            conn.listenerHosts=listenerHosts
            active[conn]<-cert!=null
            conn.onAbort=function(){server.release(conn)}
            handle(conn,cert).catch(function(e) {
                conn.abort()
                if (server.onError) server.onError(e)
            })
            return true
        }
        function checkListener(ip,tls) {
            if (loopbackHosts && !ip.get_is_loopback()) throw "loopback hosts require a loopback listener"
            foreach (route in routes) route.policy.check(provider,strict)
            foreach (_,route in sockets) {
                route.access.validate(provider,strict)
                if (strict && (!route.sameOrigin || !route.requireOrigin))
                    throw "production WebSockets require same origin"
            }
            if (strict) {
                if (!hosts && !loopbackHosts) throw "production requires explicit hosts"
                if (!defaultSecurity) throw "production requires default browser policy"
                if (requireManaged && !managed) throw "production requires a pinned managed application"
            }
            if (ip.get_is_any() && hosts==null) throw "call allow_hosts before binding a wildcard address"
            if (!tls && !ip.get_is_loopback() && !browser.allowPublicHttp)
                throw "non-loopback HTTP requires allowPublicHttp"
        }
        function listen(port,host="127.0.0.1") {return bindTCP(port,host,null)}
        function bindTCP(port,host,certificate) {
            if (typeof port!="integer" || port<0 || port>65535 || stopping) throw "invalid listener"
            checkString(host)
            local ip=Gio.InetAddress.new_from_string(host)
            if (!ip) throw "expected IP address"
            checkListener(ip,certificate!=null)
            local svc=Gio.SocketService.new()
            local addr=Gio.InetSocketAddress.new(ip,port)
            local bound=svc.add_address(addr,Gio.SocketType.stream,Gio.SocketProtocol.tcp,null)
            local server=this
            local allowed=listenerHosts(bound.get_address(),bound.get_port(),certificate!=null)
            local id=svc.connect("incoming",function(raw,source) {return server.accept(raw,certificate,allowed)})
            services.append({svc=svc,id=id})
            svc.start()
            return bound.get_port()
        }
        function tlsConfig(options) {
            validateOptions(options,{certificate="string",private_key="string",http2="bool",http3="bool",minTls="string"})
            if (!("certificate" in options) || !("private_key" in options)) throw "missing TLS credentials"
            local minimum="minTls" in options?options.minTls:"1.2"
            if (minimum!="1.2" && minimum!="1.3") throw "invalid minimum TLS version"
            checkString(options.certificate)
            checkString(options.private_key)
            local tls=Gio.TlsBackend.get_default()
            if (!tls.supports_tls()) throw "TLS unavailable"
            // GIO may silently pick its system backend if a selected module
            // cannot load. Check the actual server type before binding.
            if (GLib.getenv("SQUEEZE_TLS")=="hybrid") {
                local actual=tls.get_server_connection_type()
                if (!actual || actual!=import("GObject").type_from_name("GTlsServerConnectionOpenssl"))
                    throw "Squeeze hybrid TLS backend unavailable"
            }
            local cert=Gio.TlsCertificate.new_from_files(options.certificate,options.private_key)
            // GnuTLS initializes a second trust list on its first connection.
            // Do this on memory streams before a preloaded worker loses
            // filesystem access. No handshake or network traffic is needed.
            local backend=tls.get_server_connection_type()
            if (backend && backend==import("GObject").type_from_name("GTlsServerConnectionGnutls")) {
                local io=Gio.SimpleIOStream.new(Gio.MemoryInputStream.new(),Gio.MemoryOutputStream.new_resizable())
                Gio.TlsServerConnection.new(io,cert)
            }
            local h2="http2" in options && options.http2?import("SqMux","1.0"):null
            local h3="http3" in options && options.http3
            if ((h2 || h3) && !codecBudget) {
                local backend=h2?h2:import("SqMux","1.0")
                codecBudget=backend.Budget.new(limits.codecBytes)
            }
            return {pem=cert,h2=h2,altSvc=null,minTls=minimum}
        }
        function listen_https(port,options,host="127.0.0.1") {
            local config=tlsConfig(options)
            local h3="http3" in options && options.http3
            local bound=bindTCP(port,host,config)
            if (h3) {
                try {
                    services.append({mux=S.startH3(this,bound,host,options)})
                    config.altSvc="h3=\":"+bound+"\"; ma=300"
                }
                catch (err) {
                    local listener=services.pop()
                    listener.svc.stop()
                    listener.svc.disconnect(listener.id)
                    listener.svc.close()
                    throw err
                }
            }
            return bound
        }
        function run(port=null) {
            if (port!=null) {
                if (services.len()) throw "server already listening"
                listen(port)
            }
            if (!stopping) loop.run()
        }
        function finishStop() {
            // A handler finishing during the grace period may still read.
            foreach (source in files) source.close()
            files.clear()
            if (upstreams) foreach (_,channel in upstreams) {
                try {channel.close(null)} catch (_) {}
            }
            upstreams=null
            loop.quit()
        }
        function stop() {
            if (stopping) return
            stopping=true
            foreach (entry in services) {
                if ("worker" in entry) {entry.worker.stop();continue}
                if ("mux" in entry) {entry.mux.stop(); continue}
                entry.svc.stop()
                entry.svc.disconnect(entry.id)
                entry.svc.close()
            }
            services.clear()
            // A keep-alive socket waiting for its next head owns no exchange.
            // Closing it immediately leaves the grace period for admitted work.
            local idle=clone active
            foreach (conn,negotiating in idle) if (negotiating || conn.awaitingHead) conn.abort()
            if (!active.len()) {finishStop();return}
            local server=this
            shutdownTimer=sqgi.timeout_add(limits.shutdownMs,function() {
                server.shutdownTimer=null
                // abort() removes its own connection from active.
                local remaining=clone server.active
                foreach (conn,_ in remaining) conn.abort()
                return false
            })
        }
    }
    if ("inline_async" in sqgi)
        foreach (name in ["dispatch","invoke","exchange"])
            S.Server[name] <- sqgi.inline_async(S.Server[name])
    // Choose the process boundary independently from the HTTP policy.
    // Standalone servers retain all strict HTTP checks on both platforms.
    S.StandaloneServer <- class extends S.Server {
        requireManaged=false
    }
    S.loopback <- function(limits={},rates={}) {
        return S.StandaloneServer(limits,rates).allow_loopback()
    }
    S.DevelopmentServer <- class extends S.StandaloneServer {
        strict=false
    }
}
