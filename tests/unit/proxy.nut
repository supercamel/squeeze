// Control upstream packet boundaries while the real front end owns admission,
// output accounting and downstream writes.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local host="example.test", peer="127.0.0.1"
local proxy=S.ReverseProxy({},T.bulkRates)
proxy.proxy_host(host,"http://localhost:8080",{public=true})
local front=proxy.front, route=proxy.bindings[host]
front.mapHosts(proxy.bindings,443)
local head="HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\n", body="a\0\xff"
local exchange=async function(pieces,status=200,requestFields="") {
    local upstream=T.Pipe(pieces)
    local client={connect_async=async function(address) {return upstream}}
    route.handler=@(req,res) proxy.forward(client,route.site,req,res)
    local wire=T.Pipe(["GET / HTTP/1.1\r\nHost: "+host+"\r\n"+requestFields+"Connection: close\r\n\r\n"])
    await front.handle(S.Stream(wire,front.limits),null)
    local result=wire.output()
    T.equal(result.slice(9,12),status.tostring(),"status")
    T.equal(result.slice(result.find("\r\n\r\n")+4),status==200?body:"","body")
    T.equal(upstream.closes,1,"upstream released once")
    T.equal(front.outputBytes,0,"output budget released")
    return result
}
T.run(async function() {
    T.section("a complete reply needs no producer, a partial one still does")
    for (local i=0;i<front.limits.producersPerIp;++i)
        T.check(!front.writers.acquire(peer),"hold producer")
    await exchange([head+body])
    await exchange([head+"a",body.slice(1)],429)
    await exchange([head+body+"extra"],429)
    for (local i=0;i<front.limits.producersPerIp;++i) front.writers.release(peer)

    T.section("upstream policy wins once, missing defaults still apply")
    local custom="HTTP/1.1 200 OK\r\nX-fRaMe-OPTIONS: SAMEORIGIN\r\nContent-Length: 3\r\n\r\n"
    foreach (pieces in [[custom+body],T.chop(custom+body,1)]) {
        local out=(await exchange(pieces)).tolower()
        T.equal(out.split("x-frame-options:").len(),2,"one frame policy")
        T.check(out.contains("x-frame-options: sameorigin\r\n"),"upstream override")
        T.check(out.contains("x-content-type-options: nosniff\r\n"),"other defaults")
    }
    T.section("cache and browser policy stay local to each exchange")
    local shared="HTTP/1.1 200 OK\r\nCache-Control: public, max-age=60\r\n"+
        "Content-Length: 3\r\n\r\n"+body
    foreach (split in [false,true]) {
        foreach (requestFields in ["","Cookie: theme=dark\r\n",""]) {
            local pieces=split?T.chop(shared,1):[shared]
            local out=(await exchange(pieces,200,requestFields)).tolower()
            T.equal(out.split("\r\ncache-control:").len(),2,"single cache policy")
            T.equal(out.split("\r\nx-frame-options:").len(),2,"single frame policy")
            T.check(out.contains("\r\nx-frame-options: deny\r\n"),"previous override cleared")
            if (requestFields=="") {
                T.check(out.contains("\r\ncache-control: public, max-age=60\r\n"),"anonymous response")
                T.check(out.contains("\r\nvary: cookie, authorization\r\n"),"vary by credentials")
            } else {
                T.check(out.contains("\r\ncache-control: no-store\r\n"),"private response")
            }
        }
    }
    T.section("Connection exclusions belong to just one response")
    local status="HTTP/1.1 200 OK\r\n", fields="X-One: a\r\nX-Two: b\r\nContent-Length: 3\r\n\r\n"
    local first=status+"Connection: X-One\r\nConnection: x-two\r\n"+fields+body
    foreach (pieces in [[first],T.chop(first,1)]) {
        local out=(await exchange(pieces)).tolower()
        T.check(!out.contains("x-one:") && !out.contains("x-two:"),"both named fields removed")
        local next=(await exchange([status+fields+body])).tolower()
        T.check(next.contains("x-one: a\r\n") && next.contains("x-two: b\r\n"),"fresh exclusions")
    }
    T.section("informational and final fields at every split")
    local reply="HTTP/1.1 103 Early Hints\r\nX-Interim: yes\r\n\r\n"+head+body
    for (local i=1;i<reply.len();++i) await exchange([reply.slice(0,i),reply.slice(i)])
    await exchange(T.chop(reply,1))
    T.section("validate discarded fields and shared limits")
    foreach (bad in ["\n","\r","\0","\x7f","\xff"]) {
        local invalid="HTTP/1.1 200 OK\r\nServer: x"+bad+"y\r\nContent-Length: 3\r\n\r\n"+body
        await exchange([invalid],502)
        await exchange(T.chop(invalid,1),502)
    }
    await exchange(["HTTP/1.1 103 Early Hints\r\n"+T.repeat("Server: x\r\n",front.limits.headers)+"\r\n"+head+body],502)
    local padding="HTTP/1.1 103 Early Hints\r\nServer: "
    await exchange([padding+T.repeat("x",front.limits.headerBytes-padding.len()-4)+"\r\n\r\n",head+body],502)

    T.section("complete blocks share budgets and preserve empty field sections")
    local raw="HTTP/1.1 103 Early Hints\r\n\r\n"+head+body
    await exchange([raw])
    await exchange(T.chop(raw,1))
    local prefix="HTTP/1.1 103 Early Hints\r\n"
    local known="X-Frame-Options: DENY\r\n"
    foreach (delta in [0,1]) {
        local hints=prefix+T.repeat(known,front.limits.headers-1+delta)+"\r\n"
        await exchange([hints+head+body],delta?502:200)
        local room=front.limits.headerBytes-padding.len()-4-head.len()
        local exact=padding+T.repeat("x",room+delta)+"\r\n\r\n"
        await exchange([exact,head+body],delta?502:200)
    }
    foreach (suffix in [known, "x-frame-options: DENY\r\n", "X-Frame-Options: DENY\x7f\r\n"]) {
        local dup="HTTP/1.1 200 OK\r\n"+known+suffix+"Content-Length: 3\r\n\r\n"+body
        await exchange([dup],502)
        await exchange(T.chop(dup,1),502)
    }

    T.section("a full pool hands a complete response socket to the next request")
    local Socket=class extends T.Pipe {
        checks=0
        dirtyAt=null
        events=0
        lookups=0
        function get_socket() {++lookups;return this}
        function condition_check(mask) {
            ++checks
            return dirtyAt==checks?mask:(events&mask)
        }
    }
    local pooled=S.ReverseProxy({},T.bulkRates)
    pooled.proxy_host(host,"http://localhost:8080",{public=true,pool=1})
    local site=pooled.bindings[host].site, origin=site.origins[0]
    local opened=[], hold=null
    local client={connect_async=async function(addr) {
        local socket=Socket([head+body,head+body,head+body])
        socket.readGate=hold
        opened.append(socket)
        return socket
    }}
    local start=function(path) {
        local req=T.parse(path), res=S.Response()
        req.peerIp<-peer
        return {req=req,res=res,task=pooled.forward(client,site,req,res)}
    }
    // Hold one socket until a second one has returned to the idle pool.
    local first=Socket([head+body])
    first.readGate=sqgi.Task()
    local slow={connect_async=async function(addr) {return first}}
    local req=T.parse("/slow")
    req.peerIp<-peer
    local delayed=pooled.forward(slow,site,req,S.Response())
    local ready=start("/ready")
    await ready.task
    T.equal(origin.idle.len(),1,"keep the first returned connection")
    T.check(!origin.preferReuse,"no delay for a cold pool")
    first.readGate.resolve(true)
    await delayed
    T.check(origin.preferReuse && first.closes==1 && origin.idle.len()==1,"discard overflow")
    // Hold only the short handoff alarm so test order is independent of
    // scheduling pauses. The regular request deadline remains in force.
    local schedule=sqgi.timeout_add
    sqgi.timeout_add=function(ms,fn) {return schedule(ms==2?5000:ms,fn)}
    local used=opened[0]
    used.readGate=sqgi.Task()
    local active=start("/active"), waiting=start("/next")
    T.equal(origin.waiting.len(),1,"one waiting request")
    used.readGate.resolve(true)
    await active.task
    await waiting.task
    T.equal(opened.len(),1,"handoff avoided another connect")
    T.equal(used.output().split("GET ").len(),4,"each request written exactly once")
    T.check(origin.waiting.len()==0 && origin.idle.len()==1 && waiting.res.body==body,"body and idle slot")
    T.equal(used.lookups,1,"one socket per upstream")
    T.equal(used.checks,5,"check every return, idle checkout and direct handoff")
    origin.idle[0].abort()

    T.section("idle socket state can change between requests")
    local io=GLib.IOCondition
    foreach (event in [io.in,io.hup,io.err]) {
        opened.clear()
        origin.preferReuse=false
        local warm=start("/warm")
        await warm.task
        local idle=opened[0]
        T.check(idle.checks==1 && origin.idle.len()==1,"checked before pooling")
        idle.events=event
        local replacement=start("/fresh")
        await replacement.task
        T.check(idle.checks==2 && idle.closes==1,"discard on changed socket state")
        T.check(!idle.output().contains("GET /fresh "),"no write to stale socket")
        T.check(opened.len()==2 && opened[1].output().contains("GET /fresh ") &&
            replacement.res.body==body,"replacement gets the request")
        origin.idle[0].abort()
    }

    T.section("recheck the socket and request before writing")
    foreach (mode in ["stale","cancel","busy"]) {
        opened.clear()
        origin.preferReuse=false
        local gate=sqgi.Task()
        local backend=Socket([head+body,head+body])
        backend.readGate=gate
        if (mode=="stale") backend.dirtyAt=2
        local one={connect_async=async function(addr) {return backend}}
        local running=pooled.forward(one,site,req,S.Response())
        origin.preferReuse=true
        local next=start("/next")
        T.equal(origin.waiting.len(),1,mode+" waiting")
        local extra=null
        if (mode=="busy") {
            hold=sqgi.Task()
            extra=start("/extra")
            T.equal(opened.len(),1,"full queue can still dial")
            T.equal(origin.waiting.len(),1,"bounded queue")
            hold=null
        }
        if (mode=="cancel") next.req.cancelled=true
        gate.resolve(true)
        local error=null
        try {await next.task} catch(e) {error=e}
        await running
        if (mode=="busy") {
            opened[0].readGate.resolve(true)
            await extra.task
            T.check(next.res.body==body && extra.res.body==body && opened.len()==1,"independent requests")
        } else {
            T.check(backend.closes==1 && !backend.output().contains("GET /next "),"no write after "+mode)
            if (mode=="cancel")
                T.check(error && error.httpError==502 && !opened.len(),"cancelled before send")
            else T.check(!error && opened.len()==1 && next.res.body==body,"replace stale socket")
        }
        T.equal(origin.waiting.len(),0,"no abandoned handoff")
        while (origin.idle.len()) origin.idle[0].abort()
    }
    sqgi.timeout_add=schedule
    T.section("a quiet origin returns to ordinary dialing")
    origin.preferReuse=true
    local retry=start("/timeout")
    T.equal(origin.waiting.len(),1,"wait for a possible return")
    await retry.task
    T.check(!origin.preferReuse && !origin.waiting.len() && retry.res.body==body,"grace expires")
    origin.idle[0].abort()
    origin.preferReuse=true
    site.policy.handlerMs=19
    local short=start("/short")
    T.equal(origin.waiting.len(),0,"no delay with a small deadline")
    await short.task
    origin.idle[0].abort()
})
