local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local now=0, clock=@() now
local choice=function(limiter,ip="a") {
    try {limiter.request(ip,{},null);return 0}
    catch (e) {
        if (typeof e=="table" && "httpError" in e && e.httpError==429) return e.retryAfter
        throw e
    }
}
local suite=async function() {
    T.section("configuration, snapshots and address identity")
    foreach (bad in [0,-1,false,null,1.0,"5",1073741825]) {
        foreach (key in ["idleMs","connectionsPerIp","maxPeers"])
            T.rejects(@() S.Server({},{[key]=bad}),"invalid rate limit",key)
        foreach (key in ["rate","burst","periodMs"]) {
            local opt={rate=1,burst=2}
            opt[key]<-bad
            T.rejects(@() S.Server({},{requests=opt}),"invalid rate limit",key)
        }
    }
    foreach (bad in [false,10,{},[],{rate=3},{burst=1}])
        T.rejects(@() S.Server({},{startsPerIp=bad}),"expected rate and burst","bad policy")
    T.rejects(@() S.Server({},{start=20}),"unknown rate option: start","unknown setting")
    T.rejects(@() S.Server().rate_limit("GET","/",{rate=1,burst=2,extra=0}),"unknown rate field","unknown key")
    T.rejects(@() S.Server().rate_limit("GET","relative",{}),"invalid rate route","route")
    T.equal(S.peerKey("::ffff:192.0.2.1"),"192.0.2.1","mapped IPv4")
    foreach (ip in ["::1","2001:db8::1","127.0.0.1","::ffff:abcd"])
        T.equal(S.peerKey(ip),ip,"IP "+ip)
    local settings={rate=1,burst=1}, limiter=S.RateLimiter({requestsPerIp=settings},clock)
    settings.burst=50
    T.check(!choice(limiter) && choice(limiter)==1,"snapshot of settings")
    local snapshot=limiter.stats()
    snapshot.requestsAccepted=0
    T.equal(limiter.stats().requestsAccepted,1,"snapshot of counters")

    T.section("token boundaries and Retry-After rounded up to seconds")
    foreach (rate in [1,2,3,7,31,100,1000000]) foreach (burst in [1,2,5,16])
    foreach (period in [1,37,1000,1501,60000,3600000]) {
        local cost=period*1000, interval=(cost+rate-1)/rate
        local label="rate="+rate+" burst="+burst+" ms="+period
        foreach (instant in [0,interval-1,interval,interval+1,interval*burst,900000000000000]) {
            now=0
            local r=S.RateLimiter({requestsPerIp={rate=rate,burst=burst,periodMs=period}},clock)
            for (local i=0;i<burst;++i) T.equal(choice(r),0,label+" initial "+i)
            T.equal(choice(r),(interval+999999)/1000000,label+" full wait")
            now=instant
            local available=instant>=interval*burst?burst*cost:instant*rate
            if (available>burst*cost) available=burst*cost
            for (local i=0;i<burst+1;++i) {
                local expected=available>=cost?0:(cost-available+rate*1000000-1)/(rate*1000000)
                T.equal(choice(r),expected,label+" at "+instant+" us, try "+i)
                if (!expected) available-=cost
            }
        }
    }
    T.section("global and per-address atomic admission")
    now=0
    local r=S.RateLimiter({requests={rate=1,burst=2},requestsPerIp={rate=1,burst=1,periodMs=3000}},clock)
    T.check(!choice(r,"a") && choice(r,"a")==3 && !choice(r,"b"),"rejected address preserves global token")
    T.equal(choice(r,"c"),1,"global exhausted")
    now=1000000
    T.equal(choice(r,"c"),0,"global rejection preserved address token")
    T.equal(choice(r,"b"),2,"longer wait applies")
    now=3000000
    T.check(!choice(r,"a") && !choice(r,"b"),"independent recovery")
    T.check(r.stats().requestsAccepted==5 && r.stats().requestsRejected==3,"request counters")

    T.section("bounded peer records, age ordering and expiration")
    now=0
    r=S.RateLimiter({maxPeers=3,idleMs=5000},clock)
    foreach (ip in ["a","b","c"]) T.equal(choice(r,ip),0,ip)
    now=1000000
    for (local i=0;i<100;++i) T.equal(choice(r,"a"),0,"touch "+i)
    now=4999999
    T.rejects(@() choice(r,"d"),503,"full table")
    now=5000000
    T.equal(choice(r,"d"),0,"reclaimed oldest")
    T.check(r.stats().trackedPeers==2 && r.stats().expired==2 && r.stats().tableFull==1,"bounded state")
    now=5500000
    T.equal(choice(r,"d"),0,"touch most recent peer")
    now=10000000
    T.equal(r.stats().trackedPeers,1,"most recent touch extends lifetime")
    now=10500000
    T.equal(r.stats().trackedPeers,0,"last peer expires on time")
    now=0
    r=S.RateLimiter({maxPeers=40,idleMs=1,requestsPerIp={rate=1,burst=1,periodMs=60000}},clock)
    for (local i=0;i<40;++i) T.equal(choice(r,"p"+i),0,i)
    now=59999999
    T.rejects(@() choice(r,"later"),503,"no early eviction during refill")
    now=60000000
    T.equal(r.stats().trackedPeers,24,"first sweep bounded")
    T.equal(r.stats().trackedPeers,8,"second sweep bounded")
    T.equal(r.stats().trackedPeers,0,"sweep completes")
    T.equal(choice(r,"later"),0,"empty list reusable")

    T.section("connection slots, start and handshake gates")
    now=0
    r=S.RateLimiter({connectionsPerIp=2,handshakes={rate=1,burst=2},
        handshakesPerIp={rate=1,burst=1},startsPerIp={rate=1,burst=2}},clock)
    T.check(r.open("a",true) && !r.open("a",true) && r.open("b",true),"per-IP TLS limit")
    T.check(!r.open("c",true) && r.open("c",false),"TLS exhaustion leaves cleartext available")
    T.check(r.open("a",false) && !r.open("a",false),"concurrent slots shared")
    r.close("a")
    T.check(!r.open("a",false),"closing a connection does not restore a start token")
    now=1000000
    T.check(r.open("a",true),"capacity and credit available")
    foreach (ip in ["a","b","a","c"]) r.close(ip)
    T.check(r.stats().activePeers==0 && r.stats().connectionsAccepted==5 &&
        r.stats().connectionsRejected==4 && r.stats().handshakesAccepted==3 &&
        r.stats().handshakesRejected==2,"connection metrics")
    r=S.RateLimiter({starts={rate=1,burst=1}},clock)
    T.check(r.open("a",false) && !r.open("b",false),"global connection start limit")
    now+=120000000
    T.check(!r.stats().trackedPeers && r.stats().activePeers==1,"live slots survive rate expiration")
    r.close("a")

    T.section("pre-body rejection, HEAD policy and forwarded headers")
    local app=S.Server(), calls=0
    now=0
    app.rates=S.RateLimiter({},clock)
    app.rate_limit("GET","/a/:id",{rate=1,burst=1,periodMs=2500})
    app.rate_limit("POST","/a/:id",{rate=1,burst=1,periodMs=3000})
    app.use(function(req,res){++calls;return true})
    app.get("/a/:id",function(req,res){res.text(req.peerIp)})
    app.post("/a/:id",function(req,res){res.text("posted")})
    local serve=async function(ip,method,path) {
        local fields=method=="POST"?"Origin: http://test\r\nExpect: 100-continue\r\nContent-Length: 1\r\n":""
        local wire=method+" "+path+" HTTP/1.1\r\nHost: test\r\nX-Forwarded-For: "+calls+"\r\n"+fields+"\r\n"
        local pipe=T.Pipe(method=="POST"?[wire,"x"]:[wire])
        pipe.ip=ip
        await app.handle(S.Stream(pipe,app.limits),null)
        return pipe
    }
    local p=await serve("192.0.2.1","GET","/a/1")
    T.check(p.output().find("192.0.2.1")!=null && calls==1,"transport IP")
    p=await serve("::ffff:192.0.2.1","HEAD","/a/2?foo")
    T.check(p.output().find("HTTP/1.1 429 Too Many Requests\r\nRetry-After: 3\r\n")==0 && calls==1,"GET covers HEAD")
    p=await serve("::1","GET","/a/2")
    T.check(p.output().find("HTTP/1.1 200")==0 && calls==2,"separate IPv6 peer")
    p=await serve("192.0.2.1","POST","/a/2")
    T.check(p.output().find("HTTP/1.1 100")==0 && calls==3,"other method")
    p=await serve("192.0.2.1","POST","/a/1")
    T.check(p.output().find("HTTP/1.1 429")==0 && p.pos==1 && calls==3,"no read or hook")
    now=3000000
    p=await serve("192.0.2.1","POST","/a/1")
    T.check(p.pos==2 && calls==4,"refill after rejection")
}
T.run(suite)
