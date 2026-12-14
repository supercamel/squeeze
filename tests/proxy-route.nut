local GLib=import("GLib")
local S=import(GLib.path_get_dirname(__FILE__)+"/../squeeze.nut")
local origin="http://localhost:"+vargv[0], root=vargv[1]
local app=S.DevelopmentServer({responseBytes=2048},{},{csrf=false}).allow_loopback()
local forward=S.proxyRoute(origin,{
    headers=["Content-Type","X-Signature"],timeoutMs=350,
    target=@(req) req.path=="/mapped"?"/inspect?"+req.query:req.target,
    onResponse=function(req,res,reply) {
        if (reply.accel==null) return false
        if (reply.status!=200 || reply.accel!="/files"+req.path) S.fail(502)
        S.sendFile(req,res,root,req.path,reply.mime)
        return true
    }
})
app.get_fallback({public=true,bodyBytes=0},forward)
app.get("/ready",{public=true},@(req) "ready")
app.post("/echo",{public=true,bodyBytes=1024},forward)
app.post("/only",{public=true},@(req) "POST only")
foreach (path in ["/alias","/.hidden","/nested/link","/nested/data"])
    app.get(path,{public=true},function(req,res){return S.sendFile(req,res,root,req.path)})
foreach (options in [{headers=["Connection"]},{headers=["X-Forwarded-For"]},{invalid=true}]) {
    try {S.proxyRoute(origin,options)} catch (_) {continue}
    throw "unexpected proxy option"
}
print(app.listen(0)+"\n")
stdout.flush()
app.run()
