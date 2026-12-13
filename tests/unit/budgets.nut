local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local prefix="POST / HTTP/1.1\r\nHost: example.test\r\nOrigin: http://example.test\r\n"
local fixed=@(n) prefix+"Content-Length: "+n+"\r\n\r\n"
local chunked=prefix+"Transfer-Encoding: chunked\r\n\r\n"
local chunk=@(data) format("%x\r\n",data.len())+data+"\r\n"
local data=T.repeat("a\x00"+"c\xff",32)
local suite=async function() {
    T.section("fixed and chunked uploads at each remaining byte count")
    local app=S.DevelopmentServer({requestBytes=64,bodyBytes=96},T.bulkRates), held=sqgi.Task(), calls=0
    app.post("/hold",async function(req,res){await held})
    app.post("/",function(req,res){++calls;res.bytes(req.body)})
    for (local used=0;used<=64;++used) {
        local wait=sqgi.Task()
        held=wait
        local request="POST /hold HTTP/1.1\r\nHost: example.test\r\nOrigin: http://example.test\r\nContent-Length: "+used+"\r\n\r\n"
        local job=app.handle(T.stream([request+data.slice(0,used)],app.limits),null)
        T.check(app.handlers==1 && app.requestBytes==used,"initial reservation "+used)
        foreach (n in [0,1,64-used,65-used,64,65]) foreach (mode in ["fixed","one","two"]) {
            local payload=data.slice(0,n), input="", before=calls
            if (mode=="fixed") input=fixed(n)+payload
            else {
                input=chunked
                if (mode=="two" && n>1) input+=chunk(payload.slice(0,n-1))+chunk(payload.slice(n-1))
                else if (n) input+=chunk(payload)
                input+="0\r\n\r\n"
            }
            foreach (width in [7,128]) {
                local pipe=T.Pipe(T.chop(input,width)), ok=used+n<=64
                await app.handle(S.Stream(pipe,app.limits),null)
                local wire=pipe.output()
                if (ok) ++before
                T.check(wire.find(ok?"HTTP/1.1 200":"HTTP/1.1 503")==0 &&
                        (!ok || wire.slice(wire.find("\r\n\r\n")+4)==payload) &&
                        app.requestBytes==used && app.handlers==1 && calls==before,
                        "held="+used+" size="+n+" mode="+mode+" width="+width)
            }
        }
        wait.resolve(true)
        await job
        T.check(!app.requestBytes && !app.handlers,"ready for next request")
    }
    T.section("truncated bodies and invalid chunk endings return all reservations")
    foreach (n in [1,2,7,15,16,17,31,32,63,64]) {
        local body=data.slice(0,n)
        foreach (wire in [fixed(n)+body,chunked+chunk(body)+"0\r\n\r\n"]) {
            for (local end=wire.find("\r\n\r\n")+4;end<wire.len();++end) {
                local p=T.Pipe([wire.slice(0,end)]), before=calls
                await app.handle(S.Stream(p,app.limits),null)
                T.check(!app.requestBytes && before==calls && p.closes==1,"truncated "+n+" at "+end)
            }
        }
        foreach (tail in ["!\n","\r!","\r\nq\r\n","\r\n0\r\n!\r\n"]) {
            local p=T.Pipe([chunked+format("%x\r\n",n)+body+tail]), before=calls
            await app.handle(S.Stream(p,app.limits),null)
            T.check(!app.requestBytes && before==calls && p.output().find("HTTP/1.1 400")==0,
                    "chunk ending "+n)
        }
    }
    T.section("timed-out HTTP/1 tasks and failed output retain correct body ownership")
    foreach (producer in [false,true]) foreach (fail in [false,true]) {
        local owner=S.DevelopmentServer({requestBytes=3}), gate=sqgi.Task(), captured=null
        owner.post("/",async function(req,res) {
            if (producer) res.stream(async function(write){captured=req;await gate;await write(req.body)})
            else {captured=req;await gate;res.bytes(req.body)}
        })
        local conn=T.stream([fixed(3)+"abc"],owner.limits), job=owner.handle(conn,null)
        await T.until(@() captured!=null,"application active")
        conn.abort()
        T.check(captured.cancelled && owner.requestBytes==3,"body retained")
        if (fail) gate.reject("aborted")
        else gate.resolve(true)
        await job
        T.check(!owner.requestBytes && !owner.producers && !owner.handlers,"body released")
    }
    foreach (mode in ["zero","error"]) for (local i=0;i<100;++i) {
        local p=T.Pipe([fixed(64)+data.slice(0,64)])
        p.mode=mode
        p.capacity=i
        await app.handle(S.Stream(p,app.limits),null)
        T.check(!app.requestBytes && !app.handlers && p.closes==1,"failed response at "+i)
    }
}
T.run(suite,60000)
