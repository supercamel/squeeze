local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local dispatch=async function(app,path,method="GET") {
    local req=T.parse(path,[],method), res=S.Response()
    await app.dispatch(req,res)
    return res
}
local suite=async function() {
    T.section("literal and parameterized routes preserve every segment")
    foreach (trailing in ["","/"]) foreach (pattern in ["/items/:id","/items/42"]) {
        local app=S.Server()
        app.get(pattern+trailing,function(req,res) {
            res.text("id" in req.params?req.params.id:"42")
        })
        foreach (segment in ["42","0","a.b","x%20y","%41",""]) {
            foreach (tail in ["","/","//","/more"]) {
                local path="/items/"+segment+tail
                local r=await dispatch(app,path+"?user=45")
                local ok=segment!="" && tail==trailing && (pattern.find(":")!=null || segment=="42")
                T.check(r.code==(ok?200:404) && (!ok || r.body==segment),pattern+trailing+" vs "+path)
            }
        }
    }
    T.section("registration order and explicit HEAD override")
    foreach (first in [true,false]) foreach (explicit in [true,false]) {
        local app=S.Server()
        local literal=function(req,res) {res.text("literal")}
        local param=function(req,res) {res.text("item="+req.params.id)}
        if (first) app.get("/p/x",literal)
        app.get("/p/:id",param)
        if (!first) app.get("/p/x",literal)
        if (explicit) app.route("HEAD","/p/x",function(req,res) {res.text("override")})
        foreach (path in ["/p/x","/p/y"]) foreach (method in ["GET","HEAD"]) {
            local r=await dispatch(app,path,method)
            local expected=path=="/p/x" && first?"literal":"item="+path.slice(-1)
            if (path=="/p/x" && explicit && method=="HEAD") expected="override"
            T.equal(r.body,expected,method+" "+path+" literalFirst="+first+" explicit="+explicit)
        }
    }
    T.section("method selection and Allow sets")
    local methods=["GET","HEAD","POST","PATCH","DELETE","OPTIONS"]
    for (local mask=0;mask<(1<<methods.len());++mask) {
        local app=S.Server(), allowed={}
        foreach (bit,m in methods) if (mask & (1<<bit)) {
            app.route(m,"/resource",function(req,res) {res.text(req.method)})
            allowed[m]<-true
        }
        if ("GET" in allowed) allowed.HEAD<-true
        foreach (m in methods) {
            local res=await dispatch(app,"/resource",m)
            local label="set="+mask+" method="+m
            if (m in allowed) T.check(res.code==200 && res.body==m,label)
            else if (!mask) T.equal(res.code,404,label)
            else {
                local list=S.list(T.field(res,"allow"))
                local correct=list.len()==allowed.len()+("OPTIONS" in allowed?0:1) && list.find("OPTIONS")!=null
                foreach (k,v in allowed) if (list.find(k)==null) correct=false
                T.check(correct && res.code==(m=="OPTIONS"?204:405),label)
            }
        }
    }
    T.section("mixed literal and parameter candidates retain Allow order and fresh captures")
    local mixed=S.Server(), noop=function(req,res) {}
    mixed.route("POST","/docs/:slug",noop)
    mixed.get("/docs/x",noop)
    mixed.route("PATCH","/:kind/x",noop)
    mixed.get("/docs/:id",noop)
    mixed.route("DELETE","/docs/x",noop)
    mixed.route("DELETE","/docs/x",noop)
    mixed.route("HEAD","/:kind/:name",noop)
    mixed.route("PUT","/docs/:id/",noop)
    mixed.route("PUT","/other/x",noop)
    local choose=@(m,path) mixed.selectRoute({method=m,path=path})
    foreach (row in [["GET","/docs/x",1],["HEAD","/docs/x",6],["GET","/docs/y",3],
                     ["POST","/docs/x",0],["PATCH","/docs/x",2],["DELETE","/docs/x",4],
                     ["PUT","/docs/x/",7],["PUT","/other/x",8]]) {
        local match=choose(row[0],row[1])
        T.check(match.route==mixed.routes[row[2]],row[0]+" "+row[1])
        match.params.stale<-true
        T.check(!("stale" in choose(row[0],row[1]).params),"fresh params "+row[2])
    }
    foreach (row in [["/docs/x","POST, GET, HEAD, PATCH, DELETE, OPTIONS"],
                     ["/docs/y","POST, GET, HEAD, OPTIONS"],["/docs/x/","PUT, OPTIONS"],
                     ["/other/x","PATCH, HEAD, PUT, OPTIONS"]]) {
        local res=await dispatch(mixed,row[0],"OPTIONS")
        T.equal(T.field(res,"allow"),row[1],row[0])
    }
    T.equal(choose("HEAD","/other/x").params.kind,"other","wildcard after literal")
    T.equal(choose("HEAD","/docs/x").params.kind,"docs","independent captures")
    T.section("ordered access decisions for explicit routes and implicit HEAD")
    // Independently predict the first non-allow decision in a three-hook chain.
    // A denied or failed decision must prevent even a registered handler running.
    foreach (verb in ["GET","HEAD","POST","PUT","PATCH","DELETE","OPTIONS"])
    foreach (pattern in ["/private/42","/private/:id"])
    foreach (implicit in (verb=="HEAD"?[false,true]:[false]))
    for (local schedule=0;schedule<27;++schedule) {
        local target=S.Server(), expected=200, visited=0, called=0, trace=""
        local add=function(index,decision) {
            target.use(async function(req,res) {
                trace+=index
                if (decision==2) throw "policy error"
                if (decision==1) {res.status(403);return false}
                return true
            })
        }
        local code=schedule
        for (local i=0;i<3;++i) {
            local decision=code%3
            code=code/3
            add(i,decision)
            if (expected==200) {
                ++visited
                if (decision) expected=decision==1?403:500
            }
        }
        target.route(implicit?"GET":verb,pattern,function(req,res) {
            ++called
            res.header("X-Handler","entered").text("restricted")
        })
        local wire=verb+" /private/42 HTTP/1.1\r\nHost: test\r\nOrigin: http://test\r\n"+
                   "Connection: close\r\nContent-Length: 0\r\n\r\n"
        local pipe=T.Pipe([wire])
        await target.handle(S.Stream(pipe,target.limits),null)
        local reply=pipe.output(), label=verb+" "+pattern+" "+schedule
        T.equal(trace,"012".slice(0,visited),label+" hook order")
        T.equal(called,expected==200?1:0,label+" handler count")
        T.check(reply.find("HTTP/1.1 "+expected+" ")==0,label+" status")
        T.equal(reply.find("X-Handler: entered")!=null,expected==200,label+" private header")
        T.equal(reply.find("restricted")!=null,expected==200 && verb!="HEAD",label+" private body")
        T.check(!target.handlers && !target.handlerPeers.len() && !target.outputBytes,label+" released")
    }
    T.section("async hooks, task budget and exception cleanup")
    local app=S.Server({handlers=1}), trace=[], gate=sqgi.Task()
    app.use(function(req,res) {trace.append(1);return true})
    app.use(async function(req,res) {
        trace.append(2)
        if (req.path=="/stop") {res.status(403);return false}
        if (req.path=="/error") throw "hook failed"
        if (req.path=="/hold") await gate
        return true
    })
    app.use(function(req,res) {trace.append(3);return true})
    app.get("/:op",function(req,res) {
        trace.append(4)
        if (req.params.op=="throw") throw "handler failed"
        res.text(req.params.op)
    })
    local held=dispatch(app,"/hold"), error=null
    T.equal(app.handlers,1,"suspended handler")
    try {await dispatch(app,"/ok")} catch(e) {error=e.httpError}
    T.equal(error,503,"busy")
    gate.resolve(true)
    T.equal((await held).body,"hold","resumed")
    foreach (path in ["/ok","/stop","/error","/throw"]) {
        trace.clear()
        error=null
        local res=null
        try {res=await dispatch(app,path)} catch(e) {error=e}
        T.equal(app.handlers,0,"handler released "+path)
        local order=""
        foreach (n in trace) order+=n
        T.equal(order,path=="/stop" || path=="/error"?"12":"1234",path)
        if (path=="/error" || path=="/throw")
            T.equal(error,path=="/error"?"hook failed":"handler failed",path)
        else T.equal(res.code,path=="/stop"?403:200,path)
    }
}
T.run(suite)
