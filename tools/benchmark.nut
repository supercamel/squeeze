// Only the loopback fixture raises rates so timing measures successful work.
local GLib=import("GLib"), S=import(vargv[0])
local requests={rate=100000,burst=100000}, downloads={rate=1073741824,burst=1073741824}
local app=S.StandaloneServer({requests=10000},{
    requests=requests,requestsPerIp=requests,download=downloads,downloadPerIp=downloads
}).allow_loopback()
local ping=function(req,res) {res.text("ok")}
local get={public=true,bodyBytes=0}
app.get("/ping",get,ping)
app.post("/sum",{public=true,bodyBytes=128,
    input={type="object",fields={a="integer",b="integer"}},
    output={type="object",fields={sum="integer"}}},function(req,res) {
    local v=req.json()
    res.json({sum=v.a+v.b})
})
local block="abc\x00"
for (local i=0;i<13;++i) block+=block
app.get("/download",{public=true,bodyBytes=0,downloadBytes=1048576},function(req,res) {
    res.stream(async function(write){
        for (local i=0;i<32;++i) await write(block)
    },"application/octet-stream",1048576)
})
for (local i=0;i<256;++i) app.get("/resource/"+i,get,ping)
app.get("/item/:id",get,function(req,res){res.text(req.params.id)})
if (vargv.len()>1 && vargv[1]=="micro") {
    local measure=function(name,count,fn) {
        for (local i=0;i<100;++i) fn()
        local t=GLib.get_monotonic_time()
        for (local i=0;i<count;++i) fn()
        print(format("%s %.3f us\n",name,(GLib.get_monotonic_time()-t).tofloat()/count))
    }
    local lines=["GET /resource/255 HTTP/1.1","Host: localhost:8080","User-Agent: sqgi-benchmark",
        "Accept: application/json, text/plain","Accept-Encoding: identity"]
    local req=S.parseHead(lines,app.limits), res=S.Response().text("ok")
    req.secure<-false
    app.browser.apply(res,app.browser.inspect(req))
    measure("parse",5000,@() S.parseHead(lines,app.limits))
    measure("serialize",5000,@() S.serialize(res,"HTTP/1.1",true,app.limits))
    measure("lookup",5000,@() app.selectRoute(req))
    return
}
print(app.listen(0,"127.0.0.1")+"\n")
stdout.flush()
app.run()
