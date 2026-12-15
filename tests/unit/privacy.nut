local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local request=function(method,extra=[]) {
    local req=T.parse("/",extra,method)
    req.secure<-true
    return req
}
local count=function(res,name) {
    local n=0
    foreach (pair in res.headers) if (pair[0].tolower()==name) ++n
    return n
}
local suite=async function() {
    T.section("storage eligibility across methods, statuses and request fields")
    local policy=S.Security({csrf=false})
    foreach (method in ["GET","HEAD","POST","PUT","PATCH","OPTIONS","DELETE"])
    // A credential field still rules out storage when its value trims to empty.
    foreach (input in [null,"Cookie: feature=on","Authorization: Example","Proxy-Authorization: Example",
                       "Cookie:","aUtHoRiZaTiOn:","Proxy-Authorization: \t"])
    foreach (mode in [null,"public, max-age=3600","private, max-age=90","no-cache"]) {
        local req=request(method,input==null?[]:[input])
        local plan=policy.inspect(req)
        // Later request mutations cannot remove the original privacy constraint.
        req.headers.clear()
        req.method="GET"
        foreach (code in [200,201,202,203,204,205,206,301,302,304,307,308,400,401,403,404,429,500,503]) {
            local res=S.Response(true).status(code)
            if (mode!=null) res.header("CaChe-CoNtRoL",mode)
            policy.apply(res,plan)
            local canStore=(method=="GET" || method=="HEAD") && input==null &&
                           [200,203,204,206,304].find(code)!=null
            local expected=canStore && mode!=null?mode:"no-store"
            T.check(T.field(res,"cache-control")==expected && count(res,"cache-control")==1,
                    "method="+method+" code="+code+" input="+input+" mode="+mode)
        }
    }
    T.section("cookie fields and authentication responses always prevent storage")
    local plan=policy.inspect(request("GET"))
    foreach (key in ["WWW-Authenticate","Proxy-Authenticate","Authentication-Info",
                     "Proxy-Authentication-Info","Cookie","Authorization","Proxy-Authorization",
                     "cookie","clear"]) foreach (cacheFirst in [true,false]) {
        local res=S.Response(true)
        if (cacheFirst) res.header("Cache-Control","public")
        if (key=="cookie") res.cookie("preference","compact")
        else if (key=="clear") res.clear_cookie("preference")
        else res.header(key,"Example")
        if (!cacheFirst) res.header("Cache-Control","public")
        policy.apply(res,plan)
        T.check(T.field(res,"cache-control")=="no-store" && count(res,"cache-control")==1,key)
    }
    foreach (name in ["Set-Cookie","Set-COOKIE","set-cookie"]) {
        local raw=S.Response(true).header(name,"theme=light")
        T.rejects(@() policy.apply(raw,plan),"use cookie or clear_cookie",name)
        local opt=S.Security({allowRawCookies=true})
        raw.header("Cache-Control","public")
        opt.apply(raw,opt.inspect(request("GET")))
        T.equal(T.field(raw,"cache-control"),"no-store","explicit exception still protected")
    }
    local mixed=S.Response(true).cookie("a","1").header("Set-Cookie","b=2")
    T.rejects(@() policy.apply(mixed,plan),"use cookie or clear_cookie","mixed fields")
    local changed=S.Response(true).cookie("a","1")
    changed.headers[0][1]="a=2"
    T.rejects(@() policy.apply(changed,plan),"use cookie or clear_cookie","modified field")
    local repeated=S.Response(true).cookie("a","1").cookie("b","2").clear_cookie("c")
    policy.apply(repeated,plan)
    T.check(count(repeated,"set-cookie")==3 && count(repeated,"cache-control")==1,"multiple cookie fields")
    local duplicate=S.Response().header("Cache-Control","private").header("cache-control","public")
    T.rejects(@() policy.apply(duplicate,plan),"duplicate Cache-Control","duplicate settings")
    foreach (value in [""," ","\t",null,1])
        T.rejects(@() policy.apply(S.Response().header("Cache-Control",value),plan),"empty Cache-Control","empty")
    foreach (credentials in [true,false]) {
        local p=S.Security({cors={origins=["https://ui.test"],credentials=credentials}})
        local res=S.Response().header("Cache-Control","public")
        p.apply(res,p.inspect(request("GET",["Origin: https://ui.test"])))
        T.equal(T.field(res,"cache-control"),credentials?"no-store":"public","credentialed CORS")
        T.equal(T.field(res,"vary"),credentials?"Origin":"Origin, Cookie, Authorization","CORS cache keys")
    }
    foreach (val in ["*","CoOkIe, AUTHORIZATION","Accept-Encoding, cookie"]) {
        local res=S.Response().header("Cache-Control","public").header("Vary",val)
        policy.apply(res,plan)
        T.equal(T.field(res,"vary"),val=="Accept-Encoding, cookie"?val+", Authorization":val,"vary keys")
    }

    T.section("conditional and ranged fixed assets retain revalidation semantics")
    local asset=S.asset("abcdef","text/plain",true)
    foreach (method in ["GET","HEAD"]) foreach (cache in [null,"public, max-age=60"])
    foreach (cookie in [true,false]) foreach (extra in [[],["If-None-Match: *"],["Range: bytes=1-2"],
                              ["Range: bytes=90-"],["Accept-Encoding: gzip"]]) {
        local input=clone extra
        if (cookie) input.append("Cookie: layout=grid")
        local req=request(method,input), res=S.Response(true)
        if (cache) res.header("Cache-Control",cache)
        asset(req,res)
        policy.apply(res,policy.inspect(req))
        local expected=(cookie || res.code>=400)?"no-store":cache?cache:"no-cache"
        T.check(T.field(res,"cache-control")==expected && count(res,"cache-control")==1 &&
                T.field(res,"etag")!=null && T.field(res,"vary")==
                (expected=="no-store"?"Accept-Encoding":"Accept-Encoding, Cookie, Authorization"),method+" asset "+res.code)
    }

    T.section("browser isolation defaults and independent overrides")
    foreach (resource in [false,"same-origin","same-site","cross-origin"])
    foreach (opener in [false,"same-origin","same-origin-allow-popups","unsafe-none"]) {
        local p=S.Security({resourcePolicy=resource,openerPolicy=opener})
        local res=S.Response()
        p.apply(res,p.inspect(request("GET")))
        T.equal(T.field(res,"cross-origin-resource-policy"),resource?resource:null,"resource")
        T.equal(T.field(res,"cross-origin-opener-policy"),opener?opener:null,"opener")
    }
    foreach (bad in ["","*",1,true,null,"same-origin\n"]) {
        T.rejects(@() S.Security({resourcePolicy=bad}),"invalid resource policy","resource")
        T.rejects(@() S.Security({openerPolicy=bad}),"invalid opener policy","opener")
    }
    foreach (bad in ["yes",1,null])
        T.rejects(@() S.Security({allowRawCookies=bad}),"expected boolean: allowRawCookies","raw flag")

    T.section("generic error status handling and header isolation")
    local app=S.DevelopmentServer({},T.bulkRates), failure=null
    app.get("/",function(req,res) {
        res.header("Cache-Control","public").cookie("x","1",{secure=false}).text("discard")
        throw {httpError=failure,detail="discard"}
    })
    foreach (code in [null,false,true,[],{},-1,0,100,200,302,399,400,418,429,499,500,599,600,500.0,"500"]) {
        failure=code
        local pipe=T.Pipe(["GET / HTTP/1.1\r\nHost: example.test\r\n\r\n"])
        await app.handle(S.Stream(pipe,app.limits),null)
        local status=typeof code=="integer" && code>=400 && code<=599?code:500
        local wire=pipe.output()
        T.check(wire.find("HTTP/1.1 "+status+" ")==0 && wire.find("Cache-Control: no-store\r\n")!=null &&
                wire.find("Set-Cookie")==null && wire.find("discard")==null && wire.find("public")==null &&
                wire.slice(-4)=="\r\n\r\n" && !app.handlers && pipe.closes==1,"generic error "+status)
    }
}
T.run(suite)
