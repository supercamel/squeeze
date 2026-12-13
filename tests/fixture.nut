local GLib=import("GLib")
local S=import(GLib.path_get_dirname(__FILE__)+"/../squeeze.nut")
local tight=GLib.getenv("SQUEEZE_TIGHT")=="1"
local shortIO=GLib.getenv("SQUEEZE_SHORT_IO")=="1"
local app=S.DevelopmentServer({
    handshakesPerIp=tight?1:4,bodyReadersPerIp=tight?1:8,
    webSocketsPerIp=2,connections=8,handlers=vargv.len()>2?16:5,requests=4,headers=20,headerBytes=1024,targetBytes=256,
    bodyBytes=65536,requestBytes=65536,codecBytes=65536,chunks=4,messageBytes=65536,fragments=4,
    headerMs=shortIO?400:tight?5000:750,bodyMs=shortIO?(vargv.len()>2?5000:500):1000,
    handlerMs=vargv.len()>2?5000:1000,idleMs=shortIO?600:vargv.len()>2?20000:2000,
    writeMs=vargv.len()>2?500:2000,handshakeMs=1500
})
if (GLib.getenv("SQUEEZE_DEFAULTS")!="1") {
    app.allow_hosts(["localhost"])
    app.security({
        hsts=true,csrf=vargv.len()>2 || GLib.getenv("SQUEEZE_CSRF")=="1",
        cors={origins=["https://ui.example.test"],methods=["GET","POST"],
              headers=["Content-Type","X-Requested-With"],credentials=true,exposeHeaders=["ETag"]}
    })
}
app.use(function(req,res) {
    if (req.path=="/blocked") {res.status(403);return false}
    return true
})
// A real route behind the hook distinguishes a denial from a missing route.
app.get("/blocked",function(req,res){res.text("restricted")})
app.get("/",@(req) "ok")
app.group("/api",{public=true,requireTLS=true}).get("/items/:id",{output={id="string"}},
    @(req) {id=req.params.id,hidden=true})
app.get("/public",function(req,res){res.header("Cache-Control","public, max-age=60").text("public")})
app.get("/bad-status",function(req,res){
    res.header("X-Original","discard").text("discard")
    throw {httpError="invalid"}
})
app.get("/raw-cookie",function(req,res){res.header("Set-Cookie","theme=light").text("discard")})
app.get("/browser",function(req,res){
    res.header("Cache-Control","public, max-age=60").cookie("__Host-demo","sample").clear_cookie("old").text("browser")
})
app.rate_limit("GET","/limited/:id",{rate=1,burst=1,periodMs=60000})
app.get("/limited/:id",function(req,res){res.text(req.peerIp)})
local completedUploads=0
app.get("/work",function(req,res){
    local work=app.work_stats()
    work.buffers<-app.buffer_stats()
    work.completedUploads<-completedUploads
    res.json(work)
})
app.get("/counters",function(req,res){res.json(app.rate_stats())})
app.get("/asset",S.asset("0123456789","text/plain",true))
app.get("/active",function(req,res){res.text(app.active.len().tostring())})
app.get("/users/:id",function(req,res){res.json({id=req.params.id,query=req.query,secure=req.secure})})
app.post("/echo",function(req,res){++completedUploads;res.bytes(req.body)})
app.get("/beyond-codec",function(req,res){
    local data="a"
    for (local i=0;i<16;++i) data+=data
    res.header("X-Original","large").bytes(data+"x")
})
app.post("/checked",{requireTLS=true,bodyBytes=24,json={properties=1}},function(req,res) {
    res.text(req.json().x)
})
app.post("/json",function(req,res){
    try {res.json(req.json())} catch (_) {res.status(400)}
})
// A client releases the delayed request only after it receives the fast
// reply. This tests real concurrency without relying on scheduler timing.
local gate=sqgi.Task()
app.get("/wait",async function(req,res){
    await gate
    gate=sqgi.Task()
    res.text("ready")
})
app.get("/release",function(req,res){gate.resolve(true);res.text("released")})
app.get("/hang",async function(req,res){while (!req.cancelled) await sqgi.sleep(20)})
app.get("/producer-timeout",function(req,res) {
    res.stream(async function(write) {
        // Deadline before the first write still permits a 503.
        while (!req.cancelled) await sqgi.sleep(20)
    })
})
app.get("/hold",async function(req,res){
    print("entered\n")
    stdout.flush()
    while (!req.cancelled) await sqgi.sleep(20)
    print("released\n")
    stdout.flush()
})
app.get("/error",function(req,res){throw "private detail"})
app.get("/invalid",function(req,res){res.header("X-Test","bad\nvalue")})
app.get("/empty",function(req,res){res.status(204)})
// Larger than both the native queue and the initial HTTP/2 flow window.
local block="abc\x00"
for (local i=0;i<11;++i) block+=block
app.get("/short-download",{public=true,bodyBytes=0,downloadBytes=16384},function(req,res) {
    res.stream(async function(write) {await write(block)},"application/octet-stream",16384)
})
app.get("/download",{public=true,bodyBytes=0,downloadBytes=163840},function(req,res) {
    res.stream(async function(write) {
        for (local i=0;i<20;++i) await write(block)
    },"application/octet-stream",163840)
})
// Each write fits responseBytes and the native pool. Together they exceed
// the pool and the initial HTTP/2 window, including for an open-ended reply.
foreach (path,length in {["/live"]=null,["/known"]=98304}) {
    local declared=length
    app.get(path,function(req,res) {
        res.stream(async function(write) {
            for (local i=0;i<4;++i) await write(block+block+block)
        },"application/octet-stream",declared)
    })
}
app.get("/stream",function(req,res) {
    res.stream(async function(write){
        await write("a\x00")
        await sqgi.sleep(5)
        await write("b")
    })
})
app.get("/done",function(req,res){res.text("bye");app.stop()})
local echo=async function(ws,req) {
    while (true) {
        local msg=await ws.receive()
        if (msg==null) break
        await ws.send(msg.data,msg.binary)
    }
}
app.websocket("/ws",echo,{origins=["https://example.test"],requireOrigin=false})
app.websocket("/same",echo)
app.websocket("/chat",echo,{origins=["https://example.test"],requireOrigin=true,protocols=["chat"]})
local http=app.listen(0)
local https=app.listen_https(0,{minTls=tight?"1.3":"1.2",certificate=vargv[0],private_key=vargv[1],http2=vargv.len()>2,http3=vargv.len()>3})
local sandbox=GLib.getenv("SQUEEZE_TEST_SANDBOX")
if (sandbox) S.lockdown(sandbox)
print(http+" "+https+"\n")
stdout.flush()
app.run()
