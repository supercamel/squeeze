local GLib=import("GLib"), Gio=import("Gio")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local noop=function(req,res){}
local ip=Gio.InetAddress.new_from_string("127.0.0.1")
local suite=async function() {
    T.section("invalid access declarations and production preflight")
    foreach (policy in [{public=false},{authenticated=false},{public=1},{public=true,authenticated=true},
        {permissions=[]},{authorize=noop}]) {
        T.rejects(@() S.Server().get("/",policy,noop),"invalid access policy","ambiguous access")
    }
    T.rejects(@() S.Server().get("/",{authenticated=true,authorize=true},noop),"invalid authorizer","authorizer")
    foreach (p in [null,1,[""],["a","a"],["no space"],["ok",4],[T.repeat("a",129)]])
        T.rejects(@() S.Server().get("/",{authenticated=true,permissions=p},noop),"invalid permissions","permission list")
    local startup=function(app,error) {T.rejects(@() app.checkListener(ip,false),error,error)}
    startup(S.Server().get("/",{authenticated=true},noop),"missing authentication provider")
    startup(S.Server().get("/",noop),"missing route access policy")
    startup(S.Server().websocket("/",noop),"missing route access policy")
    startup(S.Server().get("/",{public=true,bodyBytes=1},noop),"production routes require input schema or bodyBytes=0")
    startup(S.Server().post("/",{public=true,bodyBytes=0,input="integer"},noop),"production JSON input requires a body")
    startup(S.Server().websocket("/",noop,{public=true,requireOrigin=false}),"production WebSockets require same origin")
    startup(S.Server(),"production requires explicit hosts")
    startup(S.Server().allow_hosts(["test"]).security({csrf=false}),"production requires default browser policy")
    startup(S.Server().allow_hosts(["test"]),"production requires a pinned managed application")
    T.section("secure defaults and explicit portable mode")
    local defaults=S.Server().allow_loopback()
    T.check(defaults.strict && defaults.requireManaged,"managed by default")
    defaults.get("/",{public=true,bodyBytes=0},noop)
    T.rejects(@() defaults.listen(0),"production requires a pinned managed application","direct binding refused")
    T.equal(defaults.services.len(),0,"refused before binding")
    local standalone=S.StandaloneServer().allow_loopback()
    T.check(standalone.strict && !standalone.requireManaged,"portable strict HTTP")
    startup(S.StandaloneServer().allow_loopback().get("/",noop),"missing route access policy")
    startup(S.StandaloneServer().allow_loopback().production(),"production requires a pinned managed application")
    T.rejects(@() standalone.checkListener(Gio.InetAddress.new_from_string("192.0.2.1"),true),
        "loopback hosts require a loopback listener","loopback binding")
    standalone.get("/",{public=true,bodyBytes=0},noop)
    local port=standalone.listen(0)
    local names=standalone.listenerHosts(ip,port,false)
    T.check(("localhost:"+port) in names && ("127.0.0.1:"+port) in names,"assigned authority")
    T.rejects(@() standalone.checkHost({headers={}},names),421,"missing authority")
    T.rejects(@() standalone.checkHost({headers={host="localhost:"+port}},null),421,"missing bound host list")
    foreach (change in [@() standalone.allow_hosts(["example.test"]),@() standalone.allow_loopback(),
            @() standalone.use(noop),@() standalone.authenticate(noop),@() standalone.get("/later",noop),
            @() standalone.rate_limit("GET","/",{rate=1,burst=1}),@() standalone.security({csrf=false})])
        T.rejects(change,"production configuration is closed","frozen after startup")
    standalone.stop()
    T.check(!S.DevelopmentServer().strict,"relaxed routes explicitly selected")

    T.section("header admission, permission intersection and resource ownership")
    local app=S.Server({},T.bulkRates), identity=null, calls=0, hooks=0, authCalls=0
    app.authenticate(function(view) {
        ++authCalls
        if (identity=="error") throw "private diagnostic"
        if ("body" in view) return null
        return identity
    })
    app.use(function(req,res) {++hooks;return true})
    local rights=["profile.read","profile.self"]
    local fields={id="string",detail={type="string",permission="details"}}
    local options={authenticated=true,permissions=rights,authorize=@(req,user) req.params.id==user.id,
        output={type="object",fields=fields}}
    local show=function(req,res) {
        ++calls
        req.principal.permissions.details<-true
        res.json({id=req.principal.id,detail="allowed",ignore="private"})
    }
    app.get("/u/:id",options,show)
    app.post("/u/:id",options,show)
    rights.clear()
    fields.ignore<-"string"
    local exchange=async function(method,path,extra="",body="") {
        local pipe=T.Pipe([method+" "+path+" HTTP/1.1\r\nHost: test\r\nOrigin: http://test\r\nConnection: close\r\n"+extra+"\r\n",body])
        await app.handle(S.Stream(pipe,app.limits),null)
        return pipe
    }
    foreach (bad in [null,false,{},1,"error",{id=""},{id="1"},{id="1",permissions=["profile.read"]},
            {id="1",permissions=["profile.self"]},{id="2",permissions=["profile.read","profile.self"]}]) {
        identity=bad
        foreach (method in ["GET","HEAD","POST"]) {
            local p=await exchange(method,"/u/1",method=="POST"?"Content-Length: 1\r\nExpect: 100-continue\r\n":"","x")
            T.check(startswith(p.output(),"HTTP/1.1 403 ") && p.pos==1,"access denied before body")
            T.check(!hooks && !calls && !app.handlers && !app.requestBytes,"no handler, hook or reservation")
        }
    }
    identity={id="1",permissions=["profile.read","profile.self"]}
    local slow=T.Pipe(["POST /u/1 HTTP/1.1\r\nHost: test\r\nOrigin: http://test\r\nContent-Length: 1\r\n\r\n","x"])
    slow.readGate=sqgi.Task()
    slow.readGateAt=1
    local serving=app.handle(S.Stream(slow,app.limits),null)
    await T.until(@() app.readers.used==1,"reading authorized body")
    identity=null
    slow.readGate.resolve(true)
    await serving
    T.check(startswith(slow.output(),"HTTP/1.1 403 ") && !hooks && !calls,"expired during upload")
    T.check(!app.readers.used && !app.handlers && !app.requestBytes,"expired upload released")
    identity={id="1",permissions=["profile.read","profile.self"]}
    local ok=await exchange("GET","/u/1")
    T.check(endswith(ok.output(),"\r\n\r\n{\"id\":\"1\"}") && calls==1,"projected response")
    identity.permissions.append("details")
    ok=await exchange("GET","/u/1")
    T.check(ok.output().find("allowed")!=null && ok.output().find("private")==null,"field permission")
    local before=authCalls
    app.get("/health",{public=true},function(req,res){res.text("ok")})
    ok=await exchange("GET","/health")
    T.check(authCalls==before && endswith(ok.output(),"\r\n\r\nok"),"public route")
    T.section("schema admission and relationships before hooks")
    local input={type="object",fields={start={type="integer",min=0},finish={type="integer",max=100}}}
    app.post("/range",{input=input,validate=@(v) v.start<=v.finish},function(req,res) {
        ++calls
        res.text(req.json().finish.tostring())
    })
    local oldHooks=hooks
    foreach (data in ["{}","[]","{\"start\":0,\"finish\":101}","{\"start\":5,\"finish\":3}",
                     "{\"start\":-1,\"finish\":3}","{\"start\":1,\"finish\":3,\"other\":2}","{\"start\":1,\"finish\":3}"]) {
        local p=await exchange("POST","/range","Content-Type: application/json\r\nContent-Length: "+data.len()+"\r\n",data)
        if (data=="{\"start\":1,\"finish\":3}") T.check(endswith(p.output(),"\r\n\r\n3") && hooks==oldHooks+1,"valid body")
        else T.check(startswith(p.output(),"HTTP/1.1 400 ") && hooks==oldHooks,"invalid body")
    }
    T.section("WebSocket revocation in either direction")
    local active=true, user="one", role=true
    local provider=@(view) active?{id=user,permissions=role?["chat"]:[]}:null
    local policy=S.Access({authenticated=true,permissions=["chat"]})
    local chat=S.Server().authenticate(provider), deliveries=0
    chat.websocket("/chat",async function(ws,req) {
        active=false
        local item=await ws.receive()
        if (item) ++deliveries
    },{authenticated=true,permissions=["chat"]})
    local handshake="GET /chat HTTP/1.1\r\nHost: test\r\nOrigin: http://test\r\nConnection: Upgrade\r\n"+
        "Upgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
    foreach (allow in [false,true]) {
        active=allow
        local pipe=T.Pipe([handshake,"\x81\x81"+"abcd"+"y"])
        await chat.handle(S.Stream(pipe,chat.limits),null)
        T.check(startswith(pipe.output(),allow?"HTTP/1.1 101 ":"HTTP/1.1 403 "),"upgrade admission")
        if (allow) T.check(endswith(pipe.output(),S.frame(8,"\x03\xf0")),"policy close after upgrade")
        T.check(!deliveries && !chat.sessions && !chat.handlers,"no delivery or retained session")
    }
    foreach (mode in ["inactive","changed","revoked"]) foreach (send in [false,true]) {
        active=true;user="one";role=true
        local req=T.parse("/")
        req.secure<-true
        req.peerIp<-"127.0.0.1"
        local grant=policy.admit(provider,req,{})
        local stream=T.stream(["\x81\x81"+"abcd"+"y"])
        local ws=S.WebSocket(stream,null,grant.recheck)
        T.check(grant.recheck(),"initial permission")
        active=mode!="inactive";user=mode=="changed"?"two":"one";role=mode!="revoked"
        if (send) {
            local code=null
            try {await ws.send("private")} catch (e) {code=e.wsError}
            T.equal(code,1008,"revoked send")
        } else {
            local message=await ws.receive()
            T.check(message==null,"no revoked message delivered")
        }
        T.check(ws.closed && stream.raw.output()==S.frame(8,"\x03\xf0"),"policy close only")
        stream.abort()
    }
}
T.run(suite)
