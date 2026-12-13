local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local clean=function(app) {
    local s=app.buffer_stats()
    return !s.requestBytes && !s.outputBytes && !s.uploadPeers && !s.downloadPeers && !s.codecBytes
}
local get="GET / HTTP/1.1\r\nHost: test\r\n\r\n"
local suite=async function() {
    T.section("atomic per-peer and server-wide reservations")
    foreach (input in [false,true]) foreach (same in [false,true]) {
        local app=S.Server({requestBytes=48,requestBytesPerIp=32,outputBytes=48,outputBytesPerIp=32})
        for (local held=0;held<=32;++held) {
            local a=S.BodyCharge(app,"a"), b=S.BodyCharge(app,same?"a":"b")
            if (input) a.reserve(held)
            else a.output(held)
            local available=48-held
            if (available>32) available=32
            if (same) available=32-held
            if (input) b.reserve(available)
            else b.output(available)
            local before=app.buffer_stats()
            local code=held+available==48?503:429
            if (input) T.rejects(@() b.reserve(1),code,"excess input")
            else T.rejects(@() b.output(available+1),code,"excess output")
            local after=app.buffer_stats()
            T.check(before.requestBytes==after.requestBytes && before.outputBytes==after.outputBytes &&
                after.requestBytes+after.outputBytes==held+available,"failed growth preserves charge")
            if (!input) {
                b.output(available/2)
                T.equal(app.outputBytes,held+available/2,"shrink")
                b.output(available)
                b.output(available)
                T.equal(app.outputBytes,held+available,"replace")
            }
            a.release()
            b.release()
            T.check(clean(app),"peer cleanup")
        }
    }
    T.section("one upload peer cannot occupy another peer's share")
    local app=S.Server({requestBytes=6,requestBytesPerIp=3},{},{csrf=false})
    local hold=S.BodyCharge(app,"127.0.0.1"), calls=0
    hold.reserve(2)
    app.post("/",function(req,res) {++calls;res.text("ok")})
    foreach (chunked in [false,true]) foreach (other in [true,false]) {
        local head="POST / HTTP/1.1\r\nHost: test\r\n"
        local pieces=chunked?[head+"Transfer-Encoding: chunked\r\n\r\n","1\r\na\r\n1\r\nb\r\n0\r\n\r\n"]:
                           [head+"Expect: 100-continue\r\nContent-Length: 2\r\n\r\n","ab"]
        local p=T.Pipe(pieces), before=calls
        if (other) p.ip="127.0.0.2"
        await app.handle(S.Stream(p,app.limits),null)
        T.check(p.output().find(other?"HTTP/1.1 200":"HTTP/1.1 429")!=null && calls==before+(other?1:0) &&
                app.requestBytes==2 && app.buffer_stats().uploadPeers==1,"admission")
        if (!chunked && !other) T.check(p.pos==1 && p.output().find("100 Continue")==null,"before read")
    }
    hold.release()
    T.check(clean(app),"released partial upload")
    T.section("pending output, concurrent clients and interrupted writes")
    foreach (stream in [true,false]) foreach (abort in [true,false]) {
        local server=S.DevelopmentServer({outputBytes=6,outputBytesPerIp=4}), blocked=T.Pipe([get]), gate=sqgi.Task()
        server.get("/",function(req,res) {
            if (stream) res.stream(async function(write) {
                blocked.writeGate=gate
                await write("abcd")
            })
            else {
                blocked.writeGate=gate
                res.text("abcd")
            }
        })
        server.get("/small",function(req,res){res.text("ok")})
        server.get("/large",function(req,res){res.header("X-Discard","ignore").text("xyz")})
        local conn=S.Stream(blocked,server.limits), job=server.handle(conn,null)
        await T.until(@() server.outputBytes==4,"write suspended")
        foreach (test in [["127.0.0.1","small",429],["127.0.0.2","small",200],["127.0.0.2","large",503]]) {
            local p=T.Pipe(["GET /"+test[1]+" HTTP/1.1\r\nHost: test\r\n\r\n"])
            p.ip=test[0]
            await server.handle(S.Stream(p,server.limits),null)
            T.check(p.output().find("HTTP/1.1 "+test[2])==0 && p.output().find("X-Discard")==null &&
                    server.outputBytes==4 && server.buffer_stats().downloadPeers==1,"second exchange")
        }
        if (abort) conn.abort()
        gate.resolve(true)
        await job
        T.check(!server.producers && !server.handlers && clean(server),"interrupted output cleanup")
    }
    T.section("wire metadata and WebSocket negotiation are retained across hooks")
    foreach (method in ["HEAD","GET"]) foreach (version in ["HTTP/1.0","HTTP/1.1"])
    foreach (stream in [true,false]) {
        local server=S.DevelopmentServer(), calls=0, p=T.Pipe([method+" / "+version+"\r\nHost: test\r\n\r\n"])
        server.use(function(req,res) {
            req.method=method=="HEAD"?"GET":"HEAD"
            req.version="changed"
            return true
        })
        server.get("/",function(req,res) {
            if (stream) res.stream(async function(write){++calls;await write("payload")})
            else res.text("payload")
        })
        await server.handle(S.Stream(p,server.limits),null)
        local wire=p.output(), body=wire.slice(wire.find("\r\n\r\n")+4)
        local expect=method=="HEAD"?"":stream && version=="HTTP/1.1"?"7\r\npayload\r\n0\r\n\r\n":"payload"
        T.check(wire.find(version+" 200")==0 && body==expect && calls==(stream && method=="GET"?1:0) &&
                clean(server),"original framing "+method+version)
    }
    local ws=S.Server(), upgrade="GET / HTTP/1.1\r\nHost: test\r\nOrigin: http://test\r\n"+
        "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n"+
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Protocol: chat\r\n\r\n"
    ws.use(function(req,res){req.headers.clear();return true})
    ws.websocket("/",function(socket,req){},{protocols=["chat"]})
    local p=T.Pipe([upgrade])
    await ws.handle(S.Stream(p,ws.limits),null)
    T.check(p.output().find("HTTP/1.1 101")==0 && p.output().find("Sec-WebSocket-Protocol: chat")!=null &&
            !ws.sessions,"handshake snapshot")
    T.section("expired synchronous callbacks and shutdown with idle requests")
    foreach (stage in ["hook","handler","producer"]) {
        local server=S.DevelopmentServer({handlerMs=10,writeMs=10}), captured=null, calls=0
        server.use(function(req,res) {
            captured=req
            if (stage=="hook") GLib.usleep(20000)
            return true
        })
        server.get("/",function(req,res) {
            ++calls
            if (stage=="handler") GLib.usleep(20000)
            if (stage=="producer") res.stream(async function(write){GLib.usleep(20000);await write("late")})
            else res.text("late")
        })
        local pipe=T.Pipe([get])
        await server.handle(S.Stream(pipe,server.limits),null)
        T.check(captured.cancelled && calls==(stage=="hook"?0:1) && pipe.output().find("late")==null &&
                (stage=="producer" || !pipe.output().len()) && clean(server),"late "+stage)
    }
    foreach (initial in [true,false]) {
        local server=S.Server(), pipe=T.Pipe(initial?[get]:[get,get]), gate=sqgi.Task(), count=0
        server.get("/",function(req,res){++count;pipe.readGate=gate;res.text("ok")})
        if (initial) pipe.readGate=gate
        server.accept(pipe,null)
        T.equal(server.active.len(),1,"idle connection")
        server.stop()
        T.check(!server.active.len() && server.shutdownTimer==null && pipe.closes==1,"immediate idle close")
        gate.resolve(true)
        await sqgi.sleep(1)
        T.check(count==(initial?0:1) && pipe.closes==1 && clean(server),"no dispatch after stop")
    }
}
T.run(suite)
