local GLib=import("GLib"), Gio=import("Gio")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local ip=Gio.InetAddress.new_from_string("127.0.0.1")
local request=async function(app,path,method="GET",data="",secure=false) {
    local extra=[]
    if (data.len()) extra=["Content-Type: application/json","Content-Length: "+data.len()]
    if (method=="POST") extra.append("Origin: "+(secure?"https":"http")+"://example.test")
    local req=T.parse(path,extra,method), res=S.Response(secure)
    req.secure<-secure
    req.body=data
    local plan=app.admit(req,"127.0.0.1",{["example.test"]=true})
    await app.dispatch(req,res,plan.choice)
    return res
}
local suite=async function() {
    T.section("strict loopback and response ownership")
    local app=S.loopback({},T.bulkRates)
    T.check(app.strict && !app.requireManaged && app.loopbackHosts,"strict loopback")
    app.get("/",{public=true},@(req) "hello")
    app.get("/explicit",{public=true},function(req,res) {res.text("explicit");return "ignored"})
    app.get("/old",{public=true},@(req,res) res.text("old"))
    local later=async function(req) {await sqgi.sleep(1);return req.path}
    app.get("/task",{public=true},@(req) later(req))
    app.get("/async",{public=true},async function(req,res) {res.text(await later(req))})
    app.get("/bad",{public=true},@(req) {privateField=true})
    app.get("/bad-output",{public=true,output={value="integer"}},@(req) {value="oops"})
    app.checkListener(ip,false)
    foreach (row in [["/","hello"],["/explicit","explicit"],["/old","old"],
                     ["/task","/task"],["/async","/async"]]) {
        local res=await request(app,row[0])
        T.equal(res.body,row[1],row[0])
        T.equal(T.field(res,"content-type"),"text/plain; charset=utf-8","plain text")
    }
    foreach (row in [["/","GET","1",413],["/","HEAD","1",413],
                     ["/bad","GET","","return a string or declare an output schema"],
                     ["/bad-output","GET","","invalid JSON response"]]) {
        local failure=null
        try {await request(app,row[0],row[1],row[2])}
        catch(e) {failure=typeof e=="table"?e.httpError:e}
        T.equal(failure,row[3],row[0])
        T.equal(app.handlers,0,"released handler")
    }
    local bad=S.loopback().get("/",@(r) "missing")
    T.rejects(@() bad.checkListener(ip,false),"missing route access policy","explicit access")
    local raw=S.DevelopmentServer().get("/",@(r) "raw")
    T.equal(raw.routes[0].policy.bodyBytes,raw.limits.bodyBytes,"development default unchanged")
    local port=app.listen(0)
    T.rejects(@() app.run(port),"server already listening","no duplicate bind")
    T.rejects(@() app.group("/too-late"),"production configuration is closed","group after bind")
    app.stop()

    T.section("route schema shorthand and projection")
    app=S.loopback({},T.bulkRates)
    local input={a="integer",b="integer"}, output={sum="integer"}, calls=0
    app.post("/sum",{public=true,input=input,output=output},function(req) {
        ++calls
        local v=req.json()
        return {sum=v.a+v.b,internal="hidden"}
    })
    input.c<-"integer"
    output.internal<-"string"
    app.get("/string",{public=true,output="string"},@(r) "quoted")
    app.get("/kind",{public=true,output={type="object",fields={type="string"}}},@(r) {type="item"})
    app.checkListener(ip,false)
    local good=await request(app,"/sum","POST","{\"a\":10,\"b\":32}")
    T.equal(good.body,"{\"sum\":42}","only projected keys")
    T.equal(T.field(good,"content-type"),"application/json","JSON")
    T.equal((await request(app,"/string")).body,"\"quoted\"","explicit scalar JSON")
    T.equal((await request(app,"/kind")).body,"{\"type\":\"item\"}","explicit schema")
    foreach (data in ["{}","{\"a\":1,\"b\":2,\"c\":3}","{\"a\":1,\"b\":\"2\"}"]) {
        local code=0
        try {await request(app,"/sum","POST",data)} catch(e) {code=e.httpError}
        T.equal(code,400,"closed schema")
    }
    T.equal(calls,1,"only validated input reached handler")
    foreach (invalid in [{},{x="other"},{type="object"},{type="wrong",x="bool"}])
        T.rejects(@() app.get("/bad",{public=true,output=invalid},@(r) ""), "invalid JSON schema","bad schema")

    T.section("groups compile cumulative restrictions and preserve route order")
    local grants=["base","read","detail"], needs=["base"], who="one"
    app=S.loopback({},T.bulkRates).authenticate(@(view) {id=who,permissions=grants})
    local root=app.group("/api",{authenticated=true,permissions=needs,requireTLS=true,
                                  handlerMs=1000,bodyBytes=512})
    needs.clear()
    local items=root.group("/items",{permissions=["base","read"],handlerMs=500})
    items.get("/:id",{permissions=["detail"],output={id="string"}},@(r) {id=r.params.id})
    items.get("/exact",@(r) "later")
    items.post("",{input={label="string"},bodyBytes=64},@(r) r.json().label)
    app.checkListener(ip,true)
    T.check(app.routes[0].policy.handlerMs==500 && !app.routes[0].policy.bodyBytes,"nested limits")
    T.equal((await request(app,"/api/items/exact","GET","",true)).body,
            "{\"id\":\"exact\"}","earlier group match")
    T.equal((await request(app,"/api/items","POST","{\"label\":\"value\"}",true)).body,
            "value","group root")
    foreach (missing in ["base","read","detail","tls"]) {
        grants=["base","read","detail"]
        if (missing!="tls") grants.remove(grants.find(missing))
        local status=0
        try {await request(app,"/api/items/x","GET","",missing!="tls")}
        catch(e) {status=e.httpError}
        T.equal(status,403,"required "+missing)
    }
    local fn=@(r) "ok"
    T.rejects(@() items.get("/x",{public=true},fn),"invalid access policy","no downgrade")
    T.rejects(@() items.get("/x",{requireTLS=false},fn),"cannot relax group TLS","TLS")
    T.rejects(@() items.group("/x",{handlerMs=501}),"cannot raise group limit","deadline")
    T.rejects(@() items.post("/x",{bodyBytes=513},fn),"cannot raise group limit","body")
    T.rejects(@() root.get("x",fn),"expected group path starting with /","separator")
    local protectedGroup=app.group("/p",{authenticated=true,authorize=@(r,u) false})
    T.rejects(@() protectedGroup.get("",{authorize=@(r,u) true},fn),"cannot replace group authorizer","authorizer")
    foreach (badPrefix in ["","/","x","/x/","/x//y","/x?y","/x#y"])
        T.rejects(@() app.group(badPrefix),"expected group prefix like /api","prefix")
    T.equal(app.routes.len(),3,"no partial registrations")

    T.section("WebSocket signatures and group policies")
    local socket=async function(ws,req) {}
    app.websocket("/legacy",socket,{public=true})
    app.websocket("/new",{public=true},socket)
    app.group("/private",{authenticated=true,requireTLS=true}).websocket("/chat",socket)
    foreach (path in ["/legacy","/new","/private/chat"])
        T.check(app.sockets[path].handler==socket && app.sockets[path].requireOrigin,path)
    local req=T.parse("/private/chat",["Upgrade: websocket","Connection: Upgrade"])
    req.secure<-false
    T.rejects(@() app.admit(req,"127.0.0.1",{["example.test"]=true}),403,"group TLS before upgrade")
    app.checkListener(ip,true)
}
T.run(suite)
