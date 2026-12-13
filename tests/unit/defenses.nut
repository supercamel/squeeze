local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local suite=async function() {
    T.section("JSON scalar fidelity and escape boundaries")
    foreach (n in ["-9223372036854775808","9223372036854775807","-0.0","5e-324","1.2","1e+3",
                   "1.7976931348623157e308","true","null","false","\"\\ud834\\udd1e\""]) {
        local value=S.parseJson(" \t\n"+n+"\r")
        T.equal(sqgi.json.stringify(value),sqgi.json.stringify(sqgi.json.parse(n)),n)
    }
    foreach (n in ["","true false","01","-","1.","+1","01e2","[true,]","[1 2]","[","{","{}[]","{3:4}",
                   "{\"x\":0,}","{\"a\":1,\"\\u0061\":2}","{\"k\":{\"z\":null,\"z\":false}}",
                   "9223372036854775808","-9223372036854775809","1e900","-1e900",
                   "\"\\ud800\"","\"\\udc00\"","\"\\x20\"","\"\\","\"\xff\"","\"\x00\""])
        T.rejects(@() S.parseJson(n),400,"invalid input")
    for (local i=0;i<256;++i) {
        local s=format("%c",i)
        if (i<128) T.equal(S.parseJson(sqgi.json.stringify(s)),s,"escaped byte "+i)
        else T.rejects(@() S.parseJson("\""+s+"\""),400,"non UTF-8 "+i)
    }
    T.section("JSON container, node and allocation bounds")
    for (local i=1;i<=32;++i) {
        local doc=T.repeat("[",i)+"0"+T.repeat("]",i)
        T.check(typeof S.parseJson(doc,{depth=i})=="array","depth "+i)
        T.rejects(@() S.parseJson("["+doc+"]",{depth=i}),413,"depth")
        local list="["+T.repeat("0,",i-1)+"0]"
        T.equal(S.parseJson(list,{elements=i,nodes=i+1}).len(),i,"elements")
        T.rejects(@() S.parseJson(list,{nodes=i}),413,"nodes")
        T.rejects(@() S.parseJson("[0,"+list.slice(1),{elements=i}),413,"elements")
        local body=T.repeat("a",i)
        T.equal(S.parseJson("\""+body+"\"",{stringBytes=i}),body,"string length")
        T.rejects(@() S.parseJson("\""+body+"x\"",{stringBytes=i}),413,"string length")
    }
    T.equal(S.parseJson("{\"len\":12}",{properties=1,numberBytes=2}).len,12,"key named len")
    T.rejects(@() S.parseJson("{\"x\":0,\"y\":1}",{properties=1}),413,"properties")
    T.rejects(@() S.parseJson("100",{numberBytes=2}),413,"number")
    T.rejects(@() S.parseJson("0",{budgetBytes=128}),413,"budget")
    T.equal(S.parseJson("0",{budgetBytes=129}),0,"budget boundary")
    foreach (opt in [{depth=33},{numberBytes=0},{nodes=false},{keys=3}])
        T.rejects(@() S.parseJson("0",opt),"invalid JSON limit","invalid limits")
    T.section("policy snapshot and early admission before hooks or 100 Continue")
    local app=S.Server({bodyBytes=100,handlerMs=100},T.bulkRates,{csrf=false}), hooks=0
    local opts={contentTypes=["application/json"],bodyBytes=9,json={properties=1},handlerMs=20}
    app.use(function(req,res){++hooks;return true})
    app.post("/a/:id",opts,function(req,res) {res.text(req.params.id+"="+req.json().x)})
    opts.contentTypes[0]="text/plain"
    opts.json.properties=3
    opts.bodyBytes=100
    app.post("/tls",{requireTLS=true},function(req,res){})
    app.post("/timeout",{handlerMs=5},async function(req,res) {
        while (!req.cancelled) await sqgi.sleep(2)
    })
    local exchange=async function(path,headers,body) {
        local pipe=T.Pipe(["POST "+path+" HTTP/1.1\r\nHost: test\r\n"+headers+"\r\n",body])
        await app.handle(S.Stream(pipe,app.limits),null)
        return pipe
    }
    local good="Content-Type: Application/JSON; charset=UTF-8\r\n", expect="Expect: 100-continue\r\n"
    foreach (pair in [["",415],["Content-Type: text/plain\r\n",415],
                      [good+"Content-Encoding: gzip\r\n",415],["Content-Type: application/json; x=1\r\n",415],
                      [good,413]]) {
        local p=await exchange("/a/1",expect+pair[0]+"Content-Length: 10\r\n","ignored")
        // The length check takes precedence over media type.
        T.check(p.pos==1 && p.output().find("HTTP/1.1 413")==0 && !hooks,"length before read")
        if (pair[1]==415) {
            p=await exchange("/a/1",expect+pair[0]+"Content-Length: 2\r\n","{}")
            T.check(p.pos==1 && p.output().find("HTTP/1.1 415")==0 && !hooks,"type before read")
        }
    }
    local p=await exchange("/tls",expect+"Content-Length: 1\r\n","x")
    T.check(p.pos==1 && p.output().find("HTTP/1.1 403")==0 && !hooks,"tls")
    p=await exchange("/a/1",good+"Transfer-Encoding: chunked\r\n","5\r\n12345\r\n5\r\n67890\r\n0\r\n\r\n")
    T.check(p.output().find("HTTP/1.1 413")==0 && !hooks && !app.requestBytes,"chunked")
    p=await exchange("/a/1",good+"Content-Length: 2\r\n","[}")
    T.check(p.output().find("HTTP/1.1 400")==0 && !hooks,"parse before hooks")
    p=await exchange("/a/1",good+"Content-Length: 7\r\n","{\"x\":1}")
    T.check(p.output().slice(-3)=="1=1" && hooks==1,"decoded")
    p=await exchange("/timeout","","")
    T.check(!p.output().len() && !app.handlers && !app.handlerPeers.len(),"deadline")
    T.equal(app.security_stats().byStatus[408],1,"timeout event")
    foreach (bad in [{bodyBytes=-1},{bodyBytes=101},{handlerMs=101},{requireTLS=1},{unknown=true}])
        T.rejects(@() app.get("/",bad,function(req,res){}),"invalid route option","config")
    foreach (bad in [[],["*/*"],["application/json;"],["text"],[false]])
        T.rejects(@() app.get("/",{contentTypes=bad},function(req,res){}),"invalid content types","media")
    T.section("payload accounting and independent peer quotas")
    local now=0, clock=@() now
    foreach (key in ["upload","download"]) foreach (burst in [1,2,3,32,256,4096,65536,1073741824]) {
        local spec={burst=burst,rate=burst,periodMs=1000}
        local r=S.RateLimiter({[key]=spec,[key+"PerIp"]=spec},clock)
        r.payload("a",key,burst)
        T.rejects(@() r.payload("b",key,1),429,"shared")
        now+=1000000
        r.payload("b",key,burst)
        T.equal(r.counts[key+"Bytes"],burst*2,"refill")
    }
    local r=S.RateLimiter({upload={rate=5,burst=5},uploadPerIp={rate=3,burst=3}},clock)
    r.payload("a","upload",3)
    T.rejects(@() r.payload("a","upload",2),429,"per ip")
    r.payload("b","upload",2)
    T.equal(r.stats().uploadBytes,5,"atomic")
    app=S.Server({handlersPerIp=1})
    app.get("/",function(req,res){})
    local gate=sqgi.Task()
    app.post("/hold",async function(req,res){await gate})
    local held=T.parse("/hold",[],"POST")
    held.peerIp<-"a"
    local job=app.dispatch(held,S.Response()), busy=0
    try {await app.dispatch(held,S.Response())} catch(e) {busy=e.httpError}
    local next=T.parse()
    next.peerIp<-"b"
    await app.dispatch(next,S.Response())
    T.check(busy==429 && app.handlers==1 && app.handlerPeers.len()==1,"one peer full")
    gate.resolve(true)
    await job
    T.check(!app.handlerPeers.len(),"release")
    T.section("server payload enforcement before output")
    app=S.Server({},{uploadPerIp={rate=1,burst=2},downloadPerIp={rate=1,burst=2}},{csrf=false})
    app.post("/upload",function(req,res){res.text("ok")})
    app.get("/large",function(req,res){res.header("X-Discard","1").text("big")})
    p=await exchange("/upload",expect+"Content-Length: 3\r\n","123")
    T.check(p.pos==1 && p.output().find("HTTP/1.1 413")==0 && !app.requestBytes,"early byte cap")
    local large=T.Pipe(["GET /large HTTP/1.1\r\nHost: test\r\n\r\n"])
    await app.handle(S.Stream(large,app.limits),null)
    T.check(large.output().find("HTTP/1.1 503")==0 && large.output().find("X-Discard")==null &&
            large.output().find("big")==null,"over-budget response")
    T.section("bounded event queue and redaction")
    local audit=S.Audit({eventQueue=3,eventsPerSecond=2},clock)
    for (local i=0;i<100;++i) audit.record("h2",403)
    T.check(audit.stats().queued==2 && audit.stats().dropped==98 && audit.stats().byStatus[403]==100,"rate")
    now+=1000000
    audit.record("h2",403)
    audit.record("h2",403)
    T.check(audit.drain().len()==3 && audit.stats().dropped==99 && !audit.drain().len(),"queue")
    local id=null
    app=S.Server()
    app.get("/",function(req,res){id=req.requestId;req.requestId="secret";throw "secret"})
    local pipe=T.Pipe(["GET /?secret HTTP/1.1\r\nHost: test\r\nAuthorization: secret\r\nCookie: secret\r\n\r\n"])
    await app.handle(S.Stream(pipe,app.limits),null)
    local event=app.security_events()[0]
    T.check(id.len()==36 && event.find("secret")==null && sqgi.json.parse(event).requestId==id &&
            app.security_stats().byStatus[500]==1,"safe ID and no client input")
}
T.run(suite)
