// Control completion order without depending on loopback scheduling.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local http="GET / HTTP/1.1\r\nHost: example.test\r\n\r\n"
local fixedDate="Tue, 19 Jan 2038 03:14:08 GMT"
local fixedBody="abc\x00"+"xyz"
local streamBody="3\r\nabc\r\n4\r\n\x00"+"xyz\r\n0\r\n\r\n"
local response=function(streaming) {
    local res=S.Response().header("Date",fixedDate)
    if (streaming) res.stream(async function(write) {
        await write("abc")
        await write("\x00"+"xyz")
    })
    else res.bytes(fixedBody)
    return res
}
local suite=async function() {
    T.section("bounded immediate writes and backpressure")
    local Writable=class extends T.Pipe {
        attempts=0
        retries=0
        first=null
        accept=0
        function try_write(bytes) {
            ++attempts
            first=bytes
            if (accept<0) throw "closed"
            if (accept) sent.append(bytes.get_data().slice(0,accept))
            return accept
        }
        function write_bytes_async(bytes,priority) {
            if (first && !accept && !retries)
                T.check(bytes==first,"retry the same buffer")
            ++retries
            return base.write_bytes_async(bytes,priority)
        }
    }
    foreach (n in [-1,0,3,fixedBody.len()]) {
        local pipe=Writable(["r"],2), conn=S.Stream(pipe,S.defaults), error=null
        pipe.accept=n
        try {await conn.send(fixedBody)} catch(e) {error=e}
        T.check(error==(n<0?"closed":null) && pipe.output()==(n<0?"":fixedBody),"exact prefix "+n)
        T.check(pipe.attempts==1 && !conn.writing && conn.pendingWrite==null,"single attempt "+n)
        if (n<0) continue
        local retries=pipe.retries
        await conn.send("s")
        T.check(pipe.attempts==1 && pipe.retries==retries+1,"follow-up write yields")
        await conn.fill()
        pipe.accept=1
        await conn.send("t")
        T.check(pipe.attempts==2 && pipe.output()==fixedBody+"st","new read allows one write")
    }
    local largePipe=Writable(), large=S.Stream(largePipe,S.defaults)
    await large.send(T.repeat("x",32769))
    T.check(!largePipe.attempts && largePipe.retries==2,"large sends stay asynchronous")

    T.section("interrupted responses at every byte, fixed and streaming")
    local req=T.parse()
    foreach (streaming in [true,false]) {
        local res=response(streaming)
        local wire=S.serialize(res,"HTTP/1.1",true,S.defaults)+(streaming?streamBody:fixedBody)
        foreach (width in [1,7,32768]) foreach (mode in ["zero","error"]) {
            for (local cut=0;cut<=wire.len();++cut) {
                local pipe=T.Pipe([],width), conn=S.Stream(pipe,S.defaults), error=null
                pipe.capacity=cut
                pipe.mode=mode
                try {await conn.reply(req,res,true)} catch(e) {error=e}
                conn.abort()
                local expected=cut==wire.len()?null:mode=="zero"?"write failed":"write interrupted"
                T.check(error==expected && pipe.output()==wire.slice(0,cut) &&
                    conn.committed && !conn.writing && conn.timer==null && pipe.closes==1,
                    "cut="+cut+" width="+width+" mode="+mode+" streaming="+streaming)
            }
        }
    }
    T.section("transport errors never append another response after commitment")
    foreach (streaming in [false,true]) foreach (mode in ["zero","error"]) {
        local app=S.DevelopmentServer({},T.bulkRates), calls=0, errors=0
        app.get("/",function(r,out) {
            ++calls
            local source=response(streaming)
            out.headers=source.headers
            out.producer=source.producer
            out.body=source.body
        })
        app.onError=function(err){++errors}
        local expected=response(streaming)
        app.browser.apply(expected,{secure=false,origin=null,preflight=false})
        local wire=S.serialize(expected,"HTTP/1.1",true,S.defaults)+
                   (streaming?streamBody:fixedBody)
        for (local cut=0;cut<wire.len();++cut) {
            local pipe=T.Pipe([http+http]), conn=S.Stream(pipe,app.limits)
            pipe.capacity=cut
            pipe.mode=mode
            await app.handle(conn,null)
            T.check(pipe.output()==wire.slice(0,cut) && calls==cut+1 && errors==calls &&
                    pipe.closes==1 && pipe.shutdowns==1 && conn.expired && !conn.writing &&
                    app.handlers==0 && conn.timer==null,"server interruption "+cut+" "+mode)
        }
    }
    T.section("suspended sends, cancellation, and single close ownership")
    foreach (size in [1,3,127,128,32767,32768,32769,65536]) {
        foreach (cancel in [false,true]) foreach (reject in [false,true]) {
            local pipe=T.Pipe(), conn=S.Stream(pipe,S.defaults), releases=0
            pipe.writeGate=sqgi.Task()
            conn.onAbort=function(){++releases}
            conn.arm(3000)
            conn.request=T.parse()
            local data=T.repeat("x",size), first=conn.send(data), error=null
            try {await conn.send("overlap")} catch(e) {error=e}
            T.check(error=="stream unavailable" && conn.writing,"overlap "+size)
            if (cancel) conn.abort()
            if (reject) pipe.writeGate.reject("IO error")
            else pipe.writeGate.resolve(true)
            error=null
            try {await first} catch(e) {error=e}
            T.check(!conn.writing && error==(cancel?"write failed":reject?"IO error":null) &&
                pipe.output()==(reject?"":cancel && size>32768?data.slice(0,32768):data),
                "suspended write "+size+" cancel="+cancel+" reject="+reject)
            conn.abort()
            conn.abort()
            T.check(releases==1 && conn.request.cancelled && pipe.closes==1 &&
                    conn.timer==null && conn.onAbort==null,"close "+size)
        }
    }
    T.section("raw transport tasks cancelled without a completion from the peer")
    // Return the underlying tasks directly, as GIO does. No fixture code
    // resolves them, so only the transport's cancellation can settle them.
    local Pending=class {
        closes=0
        function get_input_stream() {return this}
        function get_output_stream() {return this}
        function get_socket() {return this}
        function close() {++closes}
        reader=null
        writer=null
        closer=null
        function read_bytes_async(n,priority) {reader=sqgi.Task();return reader}
        function write_bytes_async(bytes,priority) {writer=sqgi.Task();return writer}
        function close_async(priority) {closer=sqgi.Task();return closer}
    }
    foreach (mode in ["read","write","duplex","close"]) foreach (trigger in ["abort","timeout","timer"]) {
        local pipe=Pending(), conn=S.Stream(pipe,S.defaults,"127.0.0.1"), jobs=[], tasks=[], released=0
        conn.onAbort=function(){++released}
        conn.arm(trigger=="timer"?10:5000)
        if (mode=="read" || mode=="duplex") {
            jobs.append(conn.fill())
            tasks.append(pipe.reader)
            local err=null
            try {await conn.readBlock()} catch(e) {err=e}
            T.check(err=="read in progress" && conn.pendingRead==pipe.reader,"read ownership")
        }
        if (mode=="write" || mode=="duplex") {
            jobs.append(conn.send("test"))
            tasks.append(pipe.writer)
        }
        if (mode=="close") {
            jobs.append(conn.control(pipe.close_async(0)))
            tasks.append(pipe.closer)
        }
        local cancelled=0
        foreach (i,job in jobs) jobs[i]=job.then(@(_) null,@(err) err)
        foreach (task in tasks) task.catch(function(e) {
            if (typeof e=="table" && "__cancelled" in e && e.__cancelled) ++cancelled
        })
        if (trigger=="abort") conn.abort()
        if (trigger=="timeout") conn.timeout()
        await T.until(@() cancelled==tasks.len(),mode+" "+trigger)
        foreach (job in jobs) {
            local err=await job
            T.check(err!=null,"operation failed on cancellation")
        }
        conn.abort()
        conn.timeout()
        T.check(conn.pendingRead==null && conn.pendingWrite==null && conn.pendingControl==null,
                "operation references cleared")
        T.check(!conn.writing && conn.timer==null && pipe.closes==1 && released==1,"released once")
    }

    T.section("stream deadlines across phase changes");
    {
        local pipe=Pending(), conn=S.Stream(pipe,S.defaults,"127.0.0.1")
        conn.arm(25)
        local first=conn.timer
        conn.arm(5000)
        local extended=conn.deadline
        T.check(conn.timer==first,"keep an earlier wakeup")
        local read=conn.fill().then(@(_) null,@(err) err)
        await T.until(@() conn.timer!=first,"recheck extended deadline")
        T.check(!conn.expired && conn.timer!=null && conn.deadline==extended &&
                conn.pendingRead==pipe.reader,"an early wakeup preserves the pending read")
        local second=conn.timer
        conn.arm(10)
        T.check(conn.timer!=second,"bring forward a later wakeup")
        await T.until(@() conn.expired,"shortened deadline")
        local error=await read
        T.check(error!=null && pipe.closes==1 && conn.pendingRead==null &&
                conn.timer==null && conn.deadline==null,"shorter deadline cancels exactly once")
    }
    {
        local conn=T.stream([])
        conn.arm(5000)
        conn.arm(10000)
        conn.disarm()
        T.check(conn.timer==null && conn.deadline==null && !conn.expired,"disarm after extension")
        conn.arm(5000)
        conn.deadline=GLib.get_monotonic_time()
        local error=null
        try {conn.arm(10000)} catch (e) {error=e}
        T.check(error=="closed" && conn.expired && conn.timer==null,"cannot extend an expired deadline")
    }

    T.section("late read completions after cancellation")
    foreach (stage in ["line","exact","head","WebSocket"]) {
        local pipe=T.Pipe([stage=="WebSocket"?"\x81\x80"+"abcd":http]), conn=S.Stream(pipe,S.defaults)
        pipe.readGate=sqgi.Task()
        local read=stage=="line"?conn.line(512,431):stage=="exact"?conn.exact(3):
                   stage=="head"?conn.readHead():S.WebSocket(conn).receive()
        conn.abort()
        pipe.readGate.resolve(true)
        local error=null
        try {await read} catch(e) {error=e}
        T.check(error=="closed" && conn.buffered=="" && !pipe.sent.len(),stage)
    }
    T.section("cancelled streams do not consume buffered bytes")
    foreach (stage in ["line","exact","head"]) {
        local conn=T.stream([http])
        await conn.fill()
        conn.abort()
        local error=null
        try {
            if (stage=="line") await conn.line(512,431)
            else if (stage=="exact") await conn.exact(3)
            else await conn.readHead()
        } catch (e) {error=e}
        T.check(error=="closed" && conn.offset==0,stage)
    }
    T.section("cancelled handlers and completion after stop")
    foreach (phase in ["hook","handler"]) foreach (cancel in [true,false])
    foreach (reject in [true,false]) {
        local app=S.Server(), gate=sqgi.Task(), calls=0, captured=null
        local pipe=T.Pipe([http+http]), conn=S.Stream(pipe,app.limits)
        app.use(async function(req,res) {
            captured=req
            if (phase=="hook") await gate
            return true
        })
        app.get("/",async function(req,res) {
            ++calls
            if (phase=="handler") await gate
            res.text("done")
        })
        local task=app.handle(conn,null)
        T.check(captured!=null && app.handlers==1,"suspended in "+phase)
        app.stop()
        app.stop()
        if (cancel) conn.abort()
        if (reject) gate.reject("cancelled work")
        else gate.resolve(true)
        await task
        local output=pipe.output()
        T.check(app.handlers==0 && pipe.closes==1 && conn.timer==null &&
                calls==(phase=="hook" && (cancel || reject)?0:1),"cleanup "+phase)
        if (cancel) T.check(captured.cancelled && output=="","cancel "+phase)
        else T.check(output.find(reject?"HTTP/1.1 500":"HTTP/1.1 200")==0 &&
                     output.find("Connection: close")!=null,"flush "+phase)
    }
    T.section("bounded shutdown of active connections")
    foreach (count in [1,2,4,8]) foreach (finish in [true,false]) {
        local app=S.Server({shutdownMs=30}), gate=sqgi.Task(), requests=[], pipes=[]
        app.get("/",async function(req,res) {requests.append(req);await gate;res.text("done")})
        for (local i=0;i<count;++i) {
            local p=T.Pipe([http])
            pipes.append(p)
            app.accept(p,null)
        }
        T.equal(app.handlers,count,"handlers started")
        app.stop()
        app.stop()
        T.check(app.shutdownTimer!=null && app.active.len()==count,"grace period")
        local extra=T.Pipe([http])
        app.accept(extra,null)
        T.check(extra.closes==1 && app.active.len()==count,"stop refuses additional connections")
        if (finish) gate.resolve(true)
        await T.until(@() !app.active.len(),"graceful or forced close")
        T.check(app.shutdownTimer==null && app.handlers==(finish?0:count),"cleanup")
        foreach (i,p in pipes) {
            T.check(p.closes==1 && p.shutdowns==(finish?1:0) && requests[i].cancelled==(!finish),
                    "request state "+i)
            T.check(finish?p.output().find("HTTP/1.1 200")==0:p.output()=="","reply "+i)
        }
        if (!finish) {
            gate.resolve(true)
            await T.until(@() !app.handlers,"late handlers returned")
            foreach (p in pipes) T.check(p.closes==1 && p.output()=="","no late output")
        }
    }
    T.section("HTTP/1 producer accounting after cancellation")
    foreach (reject in [true,false]) {
        local app=S.DevelopmentServer({producers=1}), gate=sqgi.Task(), p=T.Pipe([http]), captured=null
        app.get("/",function(req,res) {
            res.stream(async function(write){captured=req;await gate;await write("late")})
        })
        local conn=S.Stream(p,app.limits), task=app.handle(conn,null)
        T.check(app.producers==1 && conn.committed,"producer admitted")
        conn.abort()
        T.check(captured.cancelled && app.producers==1,"waiting producer stays charged")
        if (reject) gate.reject("failed")
        else gate.resolve(true)
        await task
        T.check(!app.producers && p.output().find("late")==null && p.closes==1,"producer released")
    }
}
T.run(suite)
