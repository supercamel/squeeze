// Each schedule holds a different client in each phase, then settles those
// requests independently. All I/O uses the in-memory adapter.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local orders=[[0,1,2],[0,2,1],[1,0,2],[1,2,0],[2,0,1],[2,1,0]]
local peers=["127.0.0.1","127.0.0.2","127.0.0.3","127.0.0.4"]
local get=@(path) "GET /"+path+" HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n"
local post="POST /echo HTTP/1.1\r\nHost: test\r\nConnection: close\r\n"
local retry=[[post+"Content-Length: 1\r\n\r\n","a"],[get("small")],[get("fast-stream")]]
local upload=0,handler=1,producer=2

local schedule=async function(start,finish,mask,chunked) {
    local app=S.DevelopmentServer({bodyReaders=2,bodyReadersPerIp=1,handlers=2,handlersPerIp=1,
                         producers=2,producersPerIp=1,requestBytes=5,outputBytes=5},{},{csrf=false})
    local gates=[sqgi.Task(),sqgi.Task(),sqgi.Task()]
    local head=post+(chunked?"Transfer-Encoding: chunked\r\n\r\n4\r\n":"Content-Length: 4\r\n\r\n")
    local pipes=[T.Pipe([head,chunked?"data\r\n0\r\n\r\n":"data"]),T.Pipe([get("hold")]),T.Pipe([get("stream")])]
    local jobs=[null,null,null], conns=[null,null,null], live=[0,0,0], calls=0
    pipes[upload].readGate=gates[upload]
    pipes[upload].readGateAt=1
    app.post("/echo",function(req,res){if (req.body=="data") ++calls;res.text("a")})
    app.get("/small",function(req,res){res.text("a")})
    app.get("/fast-stream",function(req,res){res.stream(async function(write){await write("a")})})
    app.get("/hold",async function(req,res){await gates[handler];res.text("h")})
    app.get("/stream",function(req,res){
        res.stream(async function(write){
            pipes[producer].writeGate=gates[producer]
            await write("held")
        })
    })
    local account=function() {
        local w=app.work_stats(), b=app.buffer_stats()
        T.equal(w.bodyReaders.active,live[upload],"readers")
        T.equal(w.bodyReaders.peers,live[upload],"reader peers")
        T.equal(app.handlers,live[handler],"handler count")
        T.equal(app.handlerPeers.len(),live[handler],"handler peers")
        T.equal(w.producers.active,live[producer],"producers")
        T.equal(w.producers.peers,live[producer],"producer peers")
        T.equal(b.requestBytes,4*live[upload],"retained upload")
        T.equal(b.uploadPeers,live[upload],"upload peers")
        T.equal(b.outputBytes,4*live[producer],"pending output")
        T.equal(b.downloadPeers,live[producer],"output peers")
    }
    local check=async function(stage,peer,code) {
        local pipe=T.Pipe(retry[stage])
        pipe.ip=peers[peer]
        await app.handle(S.Stream(pipe,app.limits),null)
        T.check(pipe.output().find("HTTP/1.1 "+code+" ")==0,"peer "+peer+" stage "+stage+" expected "+code)
        if (stage==upload && code==429) T.equal(pipe.pos,1,"no body read on denial")
        T.equal(pipe.closes,1,"temporary connection closed once")
        account()
    }
    foreach (i in start) {
        pipes[i].ip=peers[i]
        conns[i]=S.Stream(pipes[i],app.limits)
        jobs[i]=app.handle(conns[i],null)
        live[i]=1
        account()
    }
    // All three per-peer limits are occupied. Another peer can still use
    // the final request and output byte, and the final slot at each stage.
    foreach (i in start) {
        await check(i,i,429)
        await check(i,3,200)
    }
    foreach (i in finish) {
        local cancelled=(mask & (1<<i))!=0
        if (cancelled) {
            conns[i].abort()
            conns[i].abort()
            account()
            await check(i,i,429)
        }
        gates[i].resolve(true)
        await jobs[i]
        live[i]=0
        account()
        T.equal(pipes[i].closes,1,"single close")
        T.check(conns[i].timer==null,"timer removed")
        local output=pipes[i].output()
        if (!cancelled) {
            T.check(output.find("HTTP/1.1 200 ")==0,"normal response")
            if (i==producer) T.check(output.slice(-5)=="0\r\n\r\n","stream finished")
        } else if (i==producer) T.check(output.find("0\r\n\r\n")==null,"no successful stream terminator")
        else T.equal(output,"","no response on a cancelled request")
        await check(i,i,200)
    }
    T.equal(calls,(mask&1)?0:1,"only completed upload dispatched")
    T.equal(app.work_stats().bodyReaders.peerRejected,1+(mask&1),"reader decisions")
    T.equal(app.work_stats().producers.peerRejected,1+((mask>>2)&1),"producer decisions")
}
local suite=async function() {
    foreach (chunked in [false,true]) {
        T.section(chunked?"interleaved chunked uploads":"interleaved fixed uploads")
        foreach (start in orders) foreach (finish in orders) for (local mask=0;mask<8;++mask) {
            try {await schedule(start,finish,mask,chunked)}
            catch (e) {
                print(format("start=%d%d%d finish=%d%d%d cancelled=%d\n",start[0],start[1],start[2],
                             finish[0],finish[1],finish[2],mask))
                throw e
            }
        }
    }
}
T.run(suite,90000)
