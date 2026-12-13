local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local request=function(method,origin,tls=true,extra=[],host="example.test") {
    local lines=[method+" / HTTP/1.1","Host: "+host]
    if (origin!=null) lines.append("Origin: "+origin)
    lines.extend(extra)
    local req=S.parseHead(lines,S.defaults)
    req.secure<-tls
    return req
}
local apply=function(policy,req) {
    local res=S.Response(req.secure)
    policy.apply(res,policy.inspect(req))
    return res
}
local suite=async function() {
    T.section("framing, CSP, referrer and HTTPS transport policy")
    foreach (frame in [false,"deny","sameorigin"]) foreach (sniff in [true,false])
    foreach (hsts in [false,true,0,86400]) foreach (tls in [false,true])
    foreach (ref in [false,"no-referrer","strict-origin-when-cross-origin"]) {
        local policy=S.Security({framing=frame,nosniff=sniff,hsts=hsts,referrerPolicy=ref,
                                 csp="default-src 'self';"})
        local res=apply(policy,request("GET",null,tls))
        local expected=frame=="deny"?"DENY":frame=="sameorigin"?"SAMEORIGIN":null
        T.equal(T.field(res,"x-frame-options"),expected,"framing")
        T.equal(T.field(res,"x-content-type-options"),sniff?"nosniff":null,"nosniff")
        T.equal(T.field(res,"referrer-policy"),ref?ref:null,"referrer")
        local age=hsts==true?31536000:hsts
        T.equal(T.field(res,"strict-transport-security"),tls && hsts!=false?"max-age="+age:null,"HSTS")
        local directive=frame=="deny"?" frame-ancestors 'none'":frame=="sameorigin"?" frame-ancestors 'self'":""
        T.equal(T.field(res,"content-security-policy"),"default-src 'self';"+directive,"single CSP")
        S.serialize(res,"HTTP/1.1",true,S.defaults)
    }
    local app=S.DevelopmentServer(), prior=app.browser
    T.check(prior!=null && prior.csrf && !prior.cors && !prior.hsts,"secure defaults")
    foreach (opts in [{noSniff=true},{csrf="yes"},{nosniff=1},{hsts=-1},{hsts="true"},
                      {hsts=2147483648},{framing="allow"},{referrerPolicy="unknown"},
                      {csrf=false,csrfOrigins=["https://a"]},{csrf=true,csrfOrigins=[]},
                      {csp="x\r\ny"},{csp=" "},{csp="x,y"},{csp="FRAME-ANCESTORS 'self'"},
                      {cors=true},{cors={}},{cors={origins=[]}}]) {
        local err=null
        try {app.security(opts)} catch(e) {err=e}
        T.check(typeof err=="string" && app.browser==prior,"atomic failure")
    }
    T.rejects(@() S.Server({headers=1}),"invalid response","header count budget")
    T.rejects(@() S.Server({headerBytes=100}),"response headers too large","header bytes")
    local narrow=S.Server({headers=3},{},{nosniff=false,referrerPolicy=false,
        resourcePolicy=false,openerPolicy=false})
    T.check(narrow.browser.csrf && narrow.browser.common.len()==2,"constructor policy before limit validation")
    local custom=S.Server().security({csrf=false,csp=false})
    T.check(!custom.browser.inspect(request("POST",null)).preflight,"explicit API exception")
    local reduced=apply(custom.browser,request("GET",null))
    T.equal(T.field(reduced,"content-security-policy"),"frame-ancestors 'none'","independent framing")
    custom.security({hsts=true})
    T.rejects(@() custom.browser.inspect(request("POST",null)),403,"new policy uses strict defaults")
    T.check(!prior.hsts && prior.csrf,"policies isolated by instance")
    T.section("default listener authority and socket origins")
    local Gio=import("Gio")
    foreach (ip in ["0.0.0.0","::"])
        T.rejects(@() app.listen(0,ip),"call allow_hosts before binding a wildcard address","wildcard "+ip)
    T.equal(app.services.len(),0,"wildcards rejected before binding")
    foreach (ip in ["127.0.0.1","::1","192.0.2.1","2001:db8::1"])
    foreach (tls in [false,true]) foreach (port in [80,443,8080]) {
        local addr=Gio.InetAddress.new_from_string(ip), names=app.listenerHosts(addr,port,tls)
        local literal=ip.find(":")==null?ip:"["+ip+"]"
        T.check((literal+":"+port) in names,"listener authority")
        T.check((literal in names)==(port==(tls?443:80)),"port omission")
        T.check((("localhost:"+port) in names)==addr.get_is_loopback(),"localhost scope")
        T.rejects(@() app.checkHost(request("GET",null,tls),names),421,"unrelated hostname")
    }
    local noop=function(ws,req){}
    app.websocket("/same",noop)
    app.websocket("/native",noop,{requireOrigin=false})
    app.websocket("/other",noop,{origins=["https://ui.test"]})
    foreach (tls in [false,true]) foreach (source in [null,"null","https://ui.test","https://example.test",
                                                       "http://example.test","https://example.test:443"]) {
        local req=request("GET",source,tls)
        local same=tls?(source=="https://example.test" || source=="https://example.test:443"):source=="http://example.test"
        foreach (path,route in app.sockets) {
            local allowed=path=="/other"?source=="https://ui.test":same || (path=="/native" && source==null)
            if (allowed) {S.checkSocketOrigin(req,route);T.check(true,"allowed "+path)}
            else T.rejects(@() S.checkSocketOrigin(req,route),403,"origin denied "+path)
        }
    }
    foreach (value in ["*","null","https:","http://","http://a/path","https://a:0","https://a?b",
                       "file://test","https://a#f","https://user@host","https://a\x00"+"z",42]) {
        T.rejects(@() S.Security({cors={origins=[value]}}),"invalid origin","CORS config")
        T.rejects(@() S.Security({csrf=true,csrfOrigins=[value]}),"invalid origin","CSRF config")
    }
    foreach (k in ["methods","headers","exposeHeaders"]) foreach (v in ["*","","a b","x,y",1]) {
        local config={origins=["https://a"]}
        config[k]<-[v]
        T.rejects(@() S.Security({cors=config}),"invalid policy token",k)
    }

    T.section("same-origin CSRF validation and explicit trust")
    local strict=S.Security({csrf=true}), trusted=S.Security({csrf=true,csrfOrigins=["https://ui.test"]})
    foreach (tls in [false,true]) foreach (method in ["GET","HEAD","OPTIONS","PUT","POST","PATCH","DELETE","CUSTOM"])
    foreach (origin in [null,"null","https://example.test","https://example.test:443","http://example.test",
                         "http://EXAMPLE.test:80","https://example.test:80","https://example.test.",
                         "https://example.test:8443","https://ui.test","https://example.test/path"]) {
        local req=request(method,origin,tls,["X-Forwarded-Proto: https","X-Forwarded-Host: ui.test"])
        local safe=["GET","HEAD","OPTIONS"].find(method)!=null
        local matches=tls?["https://example.test","https://example.test:443"]:["http://example.test","http://EXAMPLE.test:80"]
        foreach (policy in [strict,trusted]) {
            local allowed=safe || (policy==trusted?origin=="https://ui.test":matches.find(origin)!=null)
            if (allowed) T.check(!policy.inspect(req).preflight,method+" allowed")
            else T.rejects(@() policy.inspect(req),403,method+" denied")
        }
    }
    foreach (host in ["[::1]","[::1]:443","[::1]:8443","EXAMPLE.test:9000"]) {
        local origin="https://"+host.tolower()
        T.check(!strict.inspect(request("POST",origin,true,[],host)).preflight,"explicit authority")
    }
    local upgrade=["Connection: Upgrade","Upgrade: websocket"]
    T.check(!strict.inspect(request("GET",null,true,upgrade)).preflight,"WebSocket GET")
    foreach (method in ["PUT","POST","DELETE","OPTIONS"])
        T.rejects(@() strict.inspect(request(method,null,true,upgrade)),400,"invalid upgrade method")
    T.section("CORS method, header and credential policy")
    local opts={origins=["https://ui.test"],headers=["X-Test","Content-Type"],methods=["PUT","GET"]}
    local policy=S.Security({cors=opts})
    opts.origins.append("https://other.test")
    opts.headers.clear()
    opts.methods.clear()
    foreach (origin in [null,"null","https://ui.test","https://other.test","https://ui.test:8443"])
    foreach (method in ["GET","POST","PUT","get"]) foreach (field in [null,"x-test","CONTENT-Type, X-Test","x-other"]) {
        local extra=["Access-Control-Request-Method: "+method]
        if (field) extra.append("Access-Control-Request-Headers: "+field)
        local req=request("OPTIONS",origin,true,extra)
        local ok=origin=="https://ui.test" && (method=="GET" || method=="PUT") && field!="x-other"
        if (!ok) T.rejects(@() policy.inspect(req),403,"preflight denied")
        else {
            local res=apply(policy,req)
            T.equal(T.field(res,"access-control-allow-origin"),origin,"allow origin")
            T.equal(T.field(res,"access-control-allow-methods"),method,"allow method")
            T.equal(T.field(res,"access-control-allow-credentials"),null,"credentials off")
            T.equal(T.field(res,"access-control-max-age"),"600","preflight age")
        }
    }
    foreach (vary in ["*","Accept-Encoding","Origin","Accept-Encoding, ORIGIN"]) {
        local res=S.Response().header("Vary",vary)
        policy.apply(res,policy.inspect(request("GET","https://ui.test")))
        T.equal(T.field(res,"vary"),vary=="Accept-Encoding"?vary+", Origin":vary,"cache key")
    }
    foreach (origin in [null,"https://example.test"]) {
        local res=apply(policy,request("GET",origin))
        T.check(!T.field(res,"access-control-allow-origin") && T.field(res,"vary")=="Origin","no grant")
    }
    local conflict=S.Response().header("Access-Control-Allow-Origin","*")
    T.rejects(@() policy.apply(conflict,policy.inspect(request("GET",null))),
              "CORS headers managed by security policy","managed header")
    foreach (field in ["Content-Length: 1","Transfer-Encoding: chunked","Expect: 100-continue",
                    "Access-Control-Request-Headers: x-test,"]) {
        local req=request("OPTIONS","https://ui.test",true,["Access-Control-Request-Method: GET",field])
        T.rejects(@() policy.inspect(req),400,"invalid preflight")
    }

    T.section("cookie octets, attributes and host prefix contracts")
    for (local i=0;i<256;++i) {
        local v="a"+format("%c",i)+"z"
        local valid=i==33 || (i>=35 && i<=43) || (i>=45 && i<=58) ||
                    (i>=60 && i<=91) || (i>=93 && i<=126)
        local res=S.Response(true)
        if (valid) T.equal(T.field(res.cookie("x",v),"set-cookie"),"x="+v+"; Path=/; Secure; HttpOnly; SameSite=Lax",i)
        else T.rejects(@() res.cookie("x",v),"invalid cookie value",i)
    }
    foreach (tls in [true,false]) foreach (secure in [true,false]) foreach (httpOnly in [true,false])
    foreach (site in ["Strict","Lax","None"]) foreach (path in ["/","/app"])
    foreach (prefix in ["","__Host-","__Secure-","__Http-","__Host-Http-"]) {
        local opts={path=path,sameSite=site,httpOnly=httpOnly,secure=secure,maxAge=90}
        local valid=(!secure || tls) && (secure || (!prefix.len() && site!="None")) &&
                    (httpOnly || prefix.find("Http-")==null) && (path=="/" || prefix.find("__Host-")!=0)
        local err=null, res=S.Response(tls)
        try {res.cookie(prefix+"demo","abc",opts).clear_cookie(prefix+"demo",opts)} catch(e) {err=e}
        if (valid) {
            local wire=S.serialize(res,"HTTP/1.1",true,S.defaults)
            T.check(!err && res.headers.len()==2 && wire.find("Max-Age=90")!=null &&
                    wire.find("Max-Age=0")!=null && wire.find("Domain=")==null,"issue and expire "+prefix)
        } else T.check(typeof err=="string" && !res.headers.len(),"reject "+prefix)
    }
    foreach (path in ["","bad","/a;b","/a b","/a,b","/a\n","/a\x00"+"b"])
        T.rejects(@() S.Response(true).cookie("x","y",{path=path}),"invalid cookie path","path")
    foreach (name in ["","a=b","a b","a:b","a\r\n"])
        T.rejects(@() S.Response(true).cookie(name,"v"),"invalid cookie","name")
    T.rejects(@() S.Response(true).cookie("x","y",{domain="example.test"}),"unknown security option: domain","domain")
    T.rejects(@() S.Response(true).cookie("x","y",{sameSite="unknown"}),"invalid SameSite","sameSite")
    T.rejects(@() S.Response(true).cookie("x",T.repeat("x",4096)),"cookie too large","limit")

    T.section("policy before body reads and handler dispatch")
    local calls=0
    app.security({csrf=true,cors={origins=["https://ui.test"]}})
    app.use(function(req,res){++calls;return true})
    foreach (input in [
        ["POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nExpect: 100-continue\r\n\r\n",403],
        ["OPTIONS / HTTP/1.1\r\nConnection: close\r\nHost: a\r\nOrigin: https://ui.test\r\nAccess-Control-Request-Method: GET\r\n\r\n",204]
    ]) {
        for (local i=1;i<input[0].len();++i) {
            local raw=T.Pipe([input[0].slice(0,i),input[0].slice(i),"x"])
            await app.handle(S.Stream(raw,app.limits),null)
            T.check(raw.output().find("HTTP/1.1 "+input[1])==0 && raw.pos==2 && !calls &&
                    !app.requestBytes && !app.handlers,"split "+i)
        }
    }
}
T.run(suite)
