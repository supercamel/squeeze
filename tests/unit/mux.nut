// The two adapters share S.Mux. A fake codec exposes the order and ownership
// of completions while all handlers, deadlines and serialization run normally.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local Codec=class {
    queue=null
    inputs=null
    results=null
    order=null
    outputs=null
    onResponse=null
    constructor() {
        queue=[]
        inputs={}
        results={}
        order=[]
        outputs=[]
    }
    function add(id,path,data="",method="POST",declared=null) {
        local n=declared==null?data.len():declared
        local head=method+" "+path+" HTTP/1.1\nhost: test\norigin: https://test\ncontent-length: "+n
        inputs[id]<-{head=head,data=data}
        queue.append(id)
    }
    function next() {return queue.len()?queue.remove(0):-1}
    function head(id) {return inputs[id].head}
    function peer_ip(id) {return "127.0.0.1"}
    function is_pending(id) {return (id in inputs) && !(id in results) && !("output" in inputs[id])}
    function begin_stream(id,header) {
        if (!is_pending(id)) return false
        inputs[id].output<-{head=header,body=""}
        return true
    }
    function download_state(id) {
        return (id in inputs) && "output" in inputs[id] && !(id in results)?1:-1
    }
    function write_download(id,data) {
        if (download_state(id)!=1) return false
        inputs[id].output.body+=data.get_data()
        return true
    }
    function finish_stream(id) {
        local out=inputs[id].output
        return respond(id,out.head,GLib.Bytes.new(out.body))
    }
    function cancel_download(id) {
        if (!(id in inputs) || !("output" in inputs[id])) return
        if (!(id in results)) order.append(id)
        results[id]<-{code=0,body="",reset=true}
    }
    function body_size(id) {return inputs[id].data.len()}
    function take_body(id) {
        inputs[id].taken<-true
        return GLib.Bytes.new(inputs[id].data)
    }
    function close() {}
    function respond(id,header,data) {
        if (id in results) throw "duplicate completion "+id
        order.append(id)
        local payload=data.get_size()?data.get_data():""
        results[id]<-{head=header,code=header.slice(9,12).tointeger(),body=payload}
        if (onResponse) onResponse(id)
        return true
    }
    function output() {return outputs.len()?GLib.Bytes.new(outputs.remove(0)):null}
    function step(readable) {return true}
}
local permutations=[]
local generate
generate=function(prefix,remaining) {
    if (!remaining.len()) {permutations.append(prefix);return}
    foreach (i,id in remaining) {
        local rest=clone remaining, sequence=clone prefix
        sequence.append(id)
        rest.remove(i)
        generate(sequence,rest)
    }
}
generate([],[0,1,2,3])

local makeMux=function(h2,app) {
    return S.Mux(app,Codec(),h2?T.stream([]):null)
}
local suite=async function() {
    T.section("multiplexed access before body transfer and response projection")
    foreach (h2 in [true,false]) {
        local app=S.Server(), allowed=false, calls=0
        app.authenticate(@(req) allowed?{id="test",permissions=["submit"]}:null)
        app.post("/",{authenticated=true,permissions=["submit"],input="integer",
            output={type="object",fields={value="integer"}}},function(req,res) {
            ++calls
            res.json({value=req.json(),privateField="hidden"})
        })
        local mux=makeMux(h2,app), codec=mux.codec
        foreach (i,status in [403,400,200]) {
            allowed=i!=0
            codec.add(i,"/",i==1?"false":"3")
            codec.inputs[i].head+="\ncontent-type: application/json"
            await mux.dispatch(codec.next())
            T.equal(codec.results[i].code,status,"status")
            T.equal("taken" in codec.inputs[i],allowed,"only authorized bodies transferred")
            T.equal(calls,i==2?1:0,"handler invocation")
            T.equal(codec.results[i].body,i==2?"{\"value\":3}":"","serialized fields")
            T.check(!app.handlers && !app.requestBytes && !app.outputBytes,"released")
        }
    }
    T.section("every completion order and result combination across four stream IDs")
    foreach (h2 in [true,false]) {
        local app=S.DevelopmentServer({handlers=4},T.bulkRates), gates={}, version=h2?"HTTP/2":"HTTP/3"
        app.post("/echo/:id",async function(req,res) {
            local id=req.params.id.tointeger()
            await gates[id]
            res.bytes(req.version+" "+req.params.id+" "+req.body)
        })
        local mux=makeMux(h2,app), codec=mux.codec, serial=0
        foreach (index,order in permutations) for (local mask=0;mask<16;++mask) {
            local jobs=[], ids=[], first=codec.order.len()
            foreach (i in [0,1,2,3]) {
                local id=h2?serial*2+1:serial*4
                ++serial
                ids.append(id)
                gates[id]<-sqgi.Task()
                codec.add(id,"/echo/"+id,"data\x00"+i)
                jobs.append(mux.dispatch(codec.next()))
            }
            T.check(app.handlers==4 && codec.order.len()==first,"wait before completion")
            foreach (pos,i in order) {
                local id=ids[i], error=(mask & (1<<i))!=0
                if (error) gates[id].reject("expected test failure")
                else gates[id].resolve(null)
                await jobs[i]
                local r=codec.results[id], label=version+" order="+index+" mask="+mask+" id="+id
                local expected=error?"":version+" "+id+" data\x00"+i
                T.check(codec.order[first+pos]==id && r.code==(error?500:200) &&
                        r.body==expected && r.head.find("Content-Length: "+expected.len()+"\r\n")!=null &&
                        app.handlers==3-pos,label)
                delete gates[id]
                delete codec.inputs[id]
                delete codec.results[id]
            }
        }
        T.equal(codec.order.len(),serial,"one reply per stream")
    }
    T.section("body length checks and binary isolation")
    foreach (h2 in [false,true]) {
        local app=S.DevelopmentServer({bodyBytes=256},T.bulkRates), mux=makeMux(h2,app), calls=0
        app.post("/body",function(req,res) {++calls;res.bytes(req.body)})
        for (local n=0;n<=257;++n) {
            local data=T.repeat("\x00"+"x",129).slice(0,n)
            foreach (delta in [-1,0,1]) {
                if (n+delta<0) continue
                local id=3*n+delta+1, before=calls
                mux.codec.add(id,"/body",data,"POST",n+delta)
                await mux.dispatch(mux.codec.next())
                local status=n+delta>256?413:delta!=0?400:200
                local r=mux.codec.results[id]
                T.check(r.code==status && r.body==(status==200?data:"") &&
                        calls==before+(status==200?1:0),"bytes="+n+" delta="+delta)
            }
        }
    }
    T.section("stream capacity, slow completion and immediate recovery")
    foreach (h2 in [false,true]) foreach (limit in [1,2,3,4,8]) {
        local app=S.Server({streams=limit}), mux=makeMux(h2,app), gate=sqgi.Task()
        app.post("/hold",async function(req,res){await gate;res.text("ok")})
        for (local id=0;id<limit+2;++id) mux.codec.add(id,"/hold")
        mux.drain()
        T.check(mux.pending==limit && app.handlers==limit && mux.codec.results.len()==2 &&
            mux.codec.results[limit].code==503 && mux.codec.results[limit+1].code==503,"full "+limit)
        gate.resolve(true)
        await T.until(@() mux.pending==0 && app.handlers==0,"completion")
        T.check(mux.pending==0 && app.handlers==0 && mux.codec.results.len()==limit+2,"released "+limit)
        mux.codec.add(100,"/hold")
        mux.drain()
        await T.until(@() mux.pending==0 && app.handlers==0,"completion")
        T.check(mux.pending==0 && mux.codec.results[100].body=="ok","reused "+limit)
    }
    T.section("completed work releases capacity before the codec exposes the reply")
    foreach (h2 in [false,true]) foreach (status in [200,500]) {
        local app=S.Server({streams=1}), mux=makeMux(h2,app), observed=[]
        app.post("/done",function(req,res) {
            if (status==500) throw "handler error"
            res.text("ok")
        })
        mux.codec.onResponse=function(id) {observed.append(mux.pending)}
        mux.codec.add(1,"/done")
        mux.drain()
        await T.until(@() observed.len()==1,"reply submitted")
        mux.codec.onResponse=null
        T.check(mux.codec.results[1].code==status && observed[0]==0 && !app.handlers,
                "slot returned at handoff "+status+" h2="+h2)
    }
    T.section("deadline and shutdown while a handler owns its stream")
    foreach (h2 in [true,false]) foreach (stop in [true,false]) {
        local app=S.Server({handlerMs=20}), mux=makeMux(h2,app)
        local gate=sqgi.Task(), captured=null
        app.post("/hold",async function(req,res) {captured=req;await gate;res.text("late")})
        mux.codec.add(1,"/hold")
        local job=mux.dispatch(mux.codec.next())
        if (stop) {mux.stop();gate.resolve(true)}
        await job
        if (stop) T.check(!mux.codec.results.len() && !app.handlers,"no response after stop")
        else {
            T.check(captured.cancelled && app.handlers==1 && mux.codec.results[1].code==503,
                    "timeout leaves underlying work accounted")
            gate.resolve(true)
            await T.until(@() mux.pending==0 && app.handlers==0,"completion")
            T.check(!app.handlers && mux.codec.order.len()==1,"no late reply")
        }
    }
    T.section("incremental producer limits, no-op writes, and closed writers")
    foreach (h2 in [true,false]) foreach (chunks in [1,2,3,4]) foreach (limit in [1,2,3,8]) {
        local app=S.DevelopmentServer({chunks=chunks,responseBytes=limit}), mux=makeMux(h2,app)
        local parts=[], lastWriter=null
        app.post("/produce",function(req,res) {
            res.stream(async function(write) {
                lastWriter=write
                foreach (part in parts) await write(part)
            })
        })
        local id=0
        foreach (p in [[],[""],["a"],["","a",""],["a","b"],["aa","bb","cc"],["ab","cd","ef","gh"],["abcdefgh","i"]]) {
            parts=p
            local data=S.concat(p)
            local accepted=0, valid=true
            foreach (part in p) {
                if (!part.len()) continue
                if (part.len()>limit || accepted>=chunks) {valid=false;break}
                ++accepted
            }
            mux.codec.add(++id,"/produce")
            await mux.dispatch(mux.codec.next())
            local r=mux.codec.results[id]
            T.check(r.code==(valid?200:accepted?0:500) && r.body==(valid?data:""),
                    "chunks="+chunks+" limit="+limit+" case="+id)
            local error=null
            try {await lastWriter("x")} catch(e) {error=e}
            T.check(error=="invalid stream chunk","producer writer closed after completion")
        }
    }
    T.section("flush ownership after output error")
    local conn=T.stream([],{},0), mux=S.Mux(S.Server(),Codec(),conn)
    mux.codec.outputs.append("abc")
    local error=null
    try {await mux.flush()} catch (e) {error=e}
    T.check(error=="write failed" && !mux.flushing && !conn.writing,"release flush on error")
    T.section("multiplexed host policy runs before application dispatch")
    foreach (h2 in [false,true]) {
        local app=S.Server(), mux=makeMux(h2,app), calls=0
        mux.listenerHosts={["test:8443"]=true}
        app.post("/",function(req,res){++calls;res.text("ok")})
        foreach (id,origin in [null,"null","http://test:8443","https://other:8443","https://test:8443"]) {
            mux.codec.add(id,"/","x")
            mux.codec.inputs[id].head="POST / HTTP/1.1\nhost: test:8443"+(origin?"\norigin: "+origin:"")
            await mux.dispatch(mux.codec.next())
            local allowed=id==4, result=mux.codec.results[id]
            T.check(result.code==(allowed?200:403) && ("taken" in mux.codec.inputs[id])==allowed &&
                    calls==(allowed?1:0),"origin check precedes native copy")
            T.check(result.head.find("X-Frame-Options: DENY\r\n")!=null &&
                    result.head.find("Referrer-Policy: no-referrer\r\n")!=null,"baseline on error and success")
        }
        mux.codec.add(5,"/")
        await mux.dispatch(mux.codec.next())
        T.equal(mux.codec.results[5].code,421,"port mismatch")
    }
    foreach (h2 in [false,true]) {
        local app=S.Server().allow_hosts(["TEST"]), mux=makeMux(h2,app), calls=0
        app.post("/",function(req,res){++calls;res.text("ok")})
        foreach (i,authority in ["test","other","test:443","Test","test."]) {
            mux.codec.add(i,"/")
            mux.codec.inputs[i].head="POST / HTTP/1.1\nhost: "+authority+"\norigin: https://"+authority
            local accepted=authority.tolower()=="test", before=calls
            await mux.dispatch(mux.codec.next())
            T.check(mux.codec.results[i].code==(accepted?200:421) &&
                    calls==before+(accepted?1:0),"authority "+authority)
        }
    }
    T.section("producer deadlines, shutdown, late completion and shared capacity")
    foreach (peerOnly in [false,true])
    foreach (h2 in [false,true]) foreach (stop in [false,true]) foreach (reject in [false,true]) {
        local app=S.DevelopmentServer({producers=peerOnly?2:1,producersPerIp=1,writeMs=50}), mux=makeMux(h2,app), other=makeMux(!h2,app)
        local busy=peerOnly?429:503
        local gate=sqgi.Task(), captured=null, writer=null, calls=0
        app.get("/",function(req,res) {
            res.stream(async function(write) {
                ++calls
                if (calls==1) {
                    captured=req
                    writer=write
                    await write("held")
                    await gate
                }
                await write("ok")
            })
        })
        mux.codec.add(1,"/","","GET")
        mux.drain()
        await T.until(@() writer!=null,"producer started")
        T.check(app.producers==1 && !app.handlers && !captured.cancelled,"one active producer")
        other.codec.add(2,"/","","GET")
        await other.dispatch(other.codec.next())
        T.check(other.codec.results[2].code==busy && calls==1,"shared limit")
        other.codec.add(3,"/","","HEAD")
        await other.dispatch(other.codec.next())
        T.check(other.codec.results[3].code==200 && calls==1,"HEAD needs no producer")
        local pipe=T.Pipe(["GET / HTTP/1.1\r\nHost: test\r\n\r\n"])
        await app.handle(S.Stream(pipe,app.limits),null)
        T.check(pipe.output().find("HTTP/1.1 "+busy)==0 && calls==1,"HTTP/1 rejects before headers")
        if (stop) {mux.stop();mux.stop()}
        await T.until(@() mux.pending==0,"producer cancellation")
        T.check(captured.cancelled && !mux.waiting.len() && app.producers==1,"slot retained")
        if (stop) T.check(!mux.codec.results.len(),"shutdown suppresses reply")
        else T.check(mux.codec.results[1].reset,"deadline resets committed stream")
        local error=null
        try {await writer("late")} catch (e) {error=e}
        T.equal(error,"invalid stream chunk","closed writer")
        if (reject) gate.reject("failed")
        else gate.resolve(true)
        await T.until(@() app.producers==0,"slot returned after application settles")
        other.codec.add(4,"/","","GET")
        await other.dispatch(other.codec.next())
        T.check(calls==2 && other.codec.results[4].body=="ok" &&
                !app.producers && !other.waiting.len() && mux.codec.order.len()==(stop?0:1),"capacity reused")
    }
    T.section("fixed stream lengths on multiplexed connections")
    foreach (h2 in [true,false]) foreach (method in ["GET","HEAD"]) foreach (size in [2,3,4,100]) {
        local app=S.DevelopmentServer({responseBytes=32}), mux=makeMux(h2,app), called=false
        app.get("/",function(req,res) {
            res.stream(async function(write){called=true;await write("abc")},"text/plain",size)
        })
        mux.codec.add(1,"/","",method)
        await mux.dispatch(mux.codec.next())
        local result=mux.codec.results[1], ok=method=="HEAD" || size==3
        T.equal(result.code,ok?200:size<3?500:0,"length mismatch before or after commitment")
        T.equal(result.body,method=="GET" && ok?"abc":"","exact payload")
        if (ok) T.check(result.head.find("Content-Length: "+size+"\r\n")!=null,"declared size")
        if (method=="HEAD") T.check(!called,"no production on HEAD")
    }
    T.section("response budget across HTTP versions and cancellation")
    foreach (h2 in [true,false]) foreach (stream in [false,true]) foreach (cancel in [true,false]) {
        local app=S.DevelopmentServer({outputBytes=6,outputBytesPerIp=5}), held=makeMux(h2,app), other=makeMux(!h2,app)
        local gate=sqgi.Task(), ran=0
        app.get("/hold",async function(req,res) {
            if (stream) res.stream(async function(write) {
                await write("ab")
                await write("cd")
                await gate
            })
            else {res.text("abcd");await gate}
        })
        app.get("/small",function(req,res){res.text("xy")})
        app.get("/head",function(req,res) {
            req.method="GET"
            res.stream(async function(write){++ran;await write("absent")})
        })
        held.codec.add(1,"/hold","","GET")
        held.drain()
        await T.until(@() stream?(("output" in held.codec.inputs[1]) &&
            held.codec.inputs[1].output.body=="abcd" && !app.outputBytes):app.outputBytes==4,"reservation")
        other.codec.add(2,"/small","","GET")
        await other.dispatch(other.codec.next())
        T.equal(other.codec.results[2].code,stream?200:429,"only buffered data remains charged")
        other.codec.add(3,"/head","","HEAD")
        await other.dispatch(other.codec.next())
        T.check(!ran && other.codec.results[3].code==200 && !other.codec.results[3].body.len(),"original HEAD")
        local pipe=T.Pipe(["GET /small HTTP/1.1\r\nHost: test\r\n\r\n"])
        await app.handle(S.Stream(pipe,app.limits),null)
        T.check(pipe.output().find(stream?"HTTP/1.1 200":"HTTP/1.1 429")==0 && app.outputBytes==(stream?0:4),"HTTP/1 shares quota")
        if (cancel) {
            held.stop()
            await T.until(@() !held.pending,"cancelled exchange")
            T.equal(app.outputBytes,stream?0:4,"late task retains buffered data only")
        }
        gate.resolve(true)
        await T.until(@() !held.pending && !app.outputBytes,"last owner")
        T.check(!app.buffer_stats().downloadPeers && (cancel?!held.codec.order.len():
                held.codec.results[1].body=="abcd"),"release after handoff")
        other.codec.add(4,"/small","","GET")
        await other.dispatch(other.codec.next())
        T.check(other.codec.results[4].body=="xy" && !app.outputBytes,"reuse")
    }
    T.section("late completions after synchronous work")
    foreach (h2 in [true,false]) foreach (stream in [true,false]) {
        local app=S.DevelopmentServer({handlerMs=10,writeMs=10}), mux=makeMux(h2,app), captured=null
        app.get("/",function(req,res) {
            captured=req
            if (stream) res.stream(async function(write){await write("late");GLib.usleep(20000)})
            else {res.text("late");GLib.usleep(20000)}
        })
        mux.codec.add(1,"/","","GET")
        await mux.dispatch(mux.codec.next())
        T.check(captured.cancelled && mux.codec.results[1].code==(stream?0:503) && !mux.codec.results[1].body.len()
                && !app.outputBytes && !app.handlers && !app.producers,"deadline")
    }
    T.section("connection end propagates to all pending handlers")
    foreach (abort in [false,true]) {
        local app=S.Server(), mux=makeMux(true,app), gate=sqgi.Task(), requests=[]
        local pipe=mux.conn.raw
        // A read completed just after cancellation must never reach feed().
        if (abort) pipe.pieces=["already queued"]
        pipe.readGate=sqgi.Task()
        local job=mux.serve()
        app.post("/",async function(req,res){requests.append(req);await gate})
        for (local i=0;i<8;++i) mux.codec.add(i,"/")
        mux.drain()
        T.equal(app.handlers,8,"eight handlers")
        if (abort) mux.conn.abort()
        pipe.readGate.resolve(true)
        await job
        await T.until(@() mux.pending==0,"all streams finished")
        foreach (req in requests) T.check(req.cancelled,"cancelled on connection end")
        T.check(!mux.waiting.len() && !mux.codec.results.len() && app.handlers==8,"no orphan deadlines")
        gate.resolve(true)
        await T.until(@() !app.handlers,"handlers returned")
        mux.conn.abort()
    }
    T.section("body ownership across protocols, timeouts and stream resets")
    foreach (h2 in [true,false]) foreach (phase in ["handler","producer"])
    foreach (event in ["timeout","reset","stop"]) foreach (failure in [false,true]) {
        local app=S.DevelopmentServer({requestBytes=5,handlerMs=100,writeMs=100})
        local m=makeMux(h2,app), other=makeMux(!h2,app), captured=null, gate=sqgi.Task()
        app.post("/hold",async function(req,res) {
            if (phase=="handler") {captured=req;await gate;res.text("done")}
            else res.stream(async function(write){captured=req;await gate;await write("done")})
        })
        app.post("/",function(req,res){res.bytes(req.body)})
        m.codec.add(1,"/hold","1234")
        m.drain()
        await T.until(@() captured!=null,"held body")
        T.equal(app.requestBytes,4,"body held once")
        other.codec.add(2,"/","ab")
        await other.dispatch(other.codec.next())
        T.check(other.codec.results[2].code==503 && !("taken" in other.codec.inputs[2]),
                "decline before native copy")
        local pipe=T.Pipe(["POST / HTTP/1.1\r\nHost: test\r\nOrigin: http://test\r\nContent-Length: 2\r\n\r\n","ab"])
        await app.handle(S.Stream(pipe,app.limits),null)
        T.check(pipe.output().find("HTTP/1.1 503")==0 && pipe.pos==1,"shared with HTTP/1")
        if (event=="stop") m.stop()
        if (event=="reset") {
            delete m.codec.inputs[1]
            m.codec.add(3,"/","a")
            m.drain()
        }
        await T.until(@() !m.pending,"cancellation")
        T.check(captured.cancelled && app.requestBytes==4 && !m.waiting.len(),"still owned by task")
        if (event=="timeout") T.equal(m.codec.results[1].code,503,"timeout returned")
        else T.check(!(1 in m.codec.results),"cancelled ticket has no result")
        if (event=="reset") T.equal(m.codec.results[3].body,"a","sibling completed at exact limit")
        if (failure) gate.reject("late failure")
        else gate.resolve(true)
        await T.until(@() !app.producers && !app.handlers && !app.requestBytes,"task released body")
        other.codec.add(4,"/","12345")
        await other.dispatch(other.codec.next())
        T.check(other.codec.results[4].body=="12345" && !app.requestBytes,"full capacity reused")
    }
}
T.run(suite)
