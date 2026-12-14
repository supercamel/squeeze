local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local post="POST /echo HTTP/1.1\r\nHost: example.test\r\n"
local tail="GET /next HTTP/1.1\r\nHost: example.test\r\n\r\n"
local chunked=post+"Transfer-Encoding: chunked\r\n\r\n"
local payload="x\x00"+"y\r\n\xff"
local cases=[
    [post+"Content-Length: 6\r\n\r\n"+payload,payload],
    [post+"Content-Length: 0\r\n\r\n",""],
    [chunked+"0\r\n\r\n",""],
    [chunked+"2\r\n"+payload.slice(0,2)+"\r\n4\r\n"+payload.slice(2)+"\r\n0\r\n\r\n",payload],
    [chunked+"A\r\n0123456789\r\n0\r\n\r\n","0123456789"]
]
local readPair=async function(pieces,expected,label) {
    local stream=T.stream(pieces), first=await stream.readHead()
    local data=await stream.readBody(first)
    local second=await stream.readHead()
    stream.disarm()
    T.check(first.path=="/echo" && first.method=="POST" && data==expected &&
            second.method=="GET" && second.path=="/next",label)
}
local failRead=async function(pieces,settings,expected,label) {
    local stream=T.stream(pieces,settings), error=null
    try {
        local req=await stream.readHead()
        await stream.readBody(req)
    } catch(e) {error=typeof e=="table" && "httpError" in e?e.httpError:e}
    stream.disarm()
    T.equal(error,expected,label)
}
local suite=async function() {
    T.section("binary strings fill the HTTP buffer and block consumers retain GBytes")
    local direct=T.stream([])
    local calls=0
    direct.input={
        async function read_string_async(n) {
            T.equal(n,16384,"read bound")
            return ++calls==1?payload:""
        }
        async function read_bytes_async(n,priority) {return GLib.Bytes.new("block")}
    }
    await direct.fill()
    T.equal(await direct.exact(payload.len()),payload,"binary string survived")
    T.equal((await direct.readBlock()).get_data(),"block","unchanged block type")
    local eof=null
    try {await direct.fill()} catch (e) {eof=e}
    T.check(eof=="eof" && !direct.pendingRead && calls==2,"cleared at EOF")

    T.section("every single cut and uniform read size across two requests")
    foreach (i,pair in cases) {
        local data=pair[0]+tail
        for (local cut=1;cut<data.len();++cut)
            await readPair([data.slice(0,cut),data.slice(cut)],pair[1],i+" cut "+cut)
        for (local n=1;n<=data.len();++n)
            await readPair(T.chop(data,n),pair[1],i+" width "+n)
    }
    T.section("EOF at every incomplete head, body, and chunk position")
    foreach (i,pair in cases) {
        for (local j=0;j<pair[0].len();++j)
            await failRead([pair[0].slice(0,j)],{},"eof",i+" truncated at "+j)
    }
    T.section("field and body limits across read boundaries")
    foreach (width in [1,2,7,16,256]) {
        local parts=T.chop(tail,width)
        local stream=T.stream(parts,{headerBytes=tail.len()})
        T.equal((await stream.readHead()).path,"/next","header at limit")
        await failRead(parts,{headerBytes=tail.len()-1},431,"header over limit")
        foreach (i in [0,3]) {
            local pieces=T.chop(cases[i][0],width)
            await failRead(pieces,{bodyBytes=5},413,"over limit "+i)
            local conn=T.stream(pieces,{bodyBytes=6})
            local req=await conn.readHead()
            T.equal(await conn.readBody(req),payload,"body at limit "+i)
            conn.disarm()
        }
        await failRead(T.chop(cases[3][0],width),{chunks=1},413,"count over limit")
        foreach (bad in ["-1\r\n","2;ext=x\r\n","\r\n","0\r\nX: y\r\n\r\n","1\r\nx\rX","1\n"])
            await failRead(T.chop(chunked+bad,width),{},400,"chunk width="+width)
        local wire=post+"Expect: 100-continue\r\nContent-Length: 1\r\n\r\nz"
        local conn=T.stream(T.chop(wire,width),{},width)
        local req=await conn.readHead()
        T.equal(await conn.readBody(req),"z","continue body")
        T.equal(conn.raw.output(),"HTTP/1.1 100 Continue\r\n\r\n","interim response")
        conn.disarm()
    }
    T.section("complete and fragmented header blocks follow the same byte rules")
    foreach (byte in [0,1,8,10,11,12,13,14,31,127,128,255]) {
        local bad=post+"X-Field: left"+(byte?format("%c",byte):"\x00")+"right\r\n\r\n"+tail
        foreach (width in [1,13,bad.len()])
            await failRead(T.chop(bad,width),{},400,byte+" width "+width)
    }
    foreach (width in [1,13,1024]) {
        local data=post+"X-A: abc\r\nX-B: def\r\n\r\n"+tail
        await failRead(T.chop(data,width),{headers=2},431,"field count width "+width)
        await failRead(T.chop("\r\n"+tail,width),{},400,"empty first line "+width)
        local conn=T.stream(T.chop(data,width),{headers=3,headerBytes=data.len()-tail.len()})
        T.equal((await conn.readHead()).headers["x-b"],"def","last field at limit")
        T.equal((await conn.readHead()).path,"/next","pipeline untouched")
    }
    T.section("binary reads and short writes at internal block boundaries")
    local data=T.repeat(payload,11000)
    foreach (size in [0,1,2,3,7,8,9,31,127,128,129,255,256,257,16383,16384,16385,
                      32767,32768,32769,65535,65536,65537]) {
        local sample=data.slice(0,size)
        foreach (width in [1,2,3,7,17,127,4096,16384]) {
            if (size>4096 && width<127) continue
            local conn=T.stream(T.chop(sample+"next",width),{},width)
            local result=await conn.exact(size)
            T.check(sample==result && (await conn.exact(4))=="next",size+" read "+width)
            await conn.send(sample)
            T.equal(conn.raw.output(),sample,size+" write "+width)
        }
    }
    local stuck=T.stream([],{},0), error=null
    try {await stuck.send("x")} catch (e) {error=e}
    T.check(error=="write failed" && !stuck.writing,"zero progress resets writer")
    T.section("direct awaits respect stream overrides")
    local Observed=class extends S.Stream {
        reads=0
        writes=0
        function fill() {
            ++reads
            return base.fill()
        }
        function send(data) {
            ++writes
            return base.send(data)
        }
    }
    local observed=Observed(T.Pipe([tail]),S.limits({}))
    local request=await observed.readHead()
    await observed.reply(request,S.Response().text("ok"),true)
    observed.disarm()
    T.check(observed.reads==1 && observed.writes==1,"fill and send overrides")
    T.check(observed.raw.output().slice(-2)=="ok","overridden send finished")
    T.section("HTTP/1.x streaming, HEAD and connection flags")
    foreach (v in ["HTTP/1.0","HTTP/1.1"]) foreach (method in ["GET","HEAD"])
        foreach (streaming in [false,true]) foreach (width in [1,3,127,32768]) {
            local conn=T.stream([],{},width), req={method=method,version=v}
            local called=false, res=S.Response()
            if (streaming) res.stream(async function(write) {
                called=true
                await write(payload)
                await write("")
                await write("z")
            })
            else res.bytes(payload)
            await conn.reply(req,res,v=="HTTP/1.1")
            conn.disarm()
            local output=conn.raw.output(), mark=output.find("\r\n\r\n")
            local head=output.slice(0,mark), body=output.slice(mark+4)
            local chunks=streaming && v=="HTTP/1.1"
            local expected=chunks?"6\r\n"+payload+"\r\n1\r\nz\r\n0\r\n\r\n":streaming?payload+"z":payload
            T.check(conn.committed && called==(streaming && method=="GET") &&
                    (head.find("Content-Length: 6")!=null)==!streaming &&
                    (head.find("Transfer-Encoding: chunked")!=null)==chunks &&
                    (head.find("Connection: close")!=null)==(v=="HTTP/1.0") &&
                    body==(method=="HEAD"?"":expected),v+" "+method+" width="+width)
        }
    T.section("known length framing and partial writes")
    foreach (version in ["HTTP/1.0","HTTP/1.1"]) foreach (method in ["GET","HEAD"]) {
        foreach (size in [0,1,7,33]) {
            local conn=T.stream([],{responseBytes=3},1), calls=0
            local res=S.Response().stream(async function(write) {
                ++calls
                for (local i=0;i<size;++i) await write("x")
            },"text/plain",size)
            await conn.reply({method=method,version=version},res,true)
            conn.disarm()
            local wire=conn.raw.output(), content=wire.slice(wire.find("\r\n\r\n")+4)
            T.check(wire.find("Content-Length: "+size+"\r\n")!=null &&
                wire.find("Transfer-Encoding")==null && calls==(method=="GET"?1:0) &&
                content.len()==(method=="GET"?size:0),"fixed stream "+method+" "+size)
        }
    }
    foreach (n in [-1,"3",3.0,true])
        T.rejects(@() S.Response().stream(function(_){},"text/plain",n),"invalid response stream","length type")
    foreach (n in [0,1,3]) {
        local conn=T.stream([]), failure=null
        local res=S.Response().stream(async function(write){await write("ab")},"text/plain",n)
        try {await conn.reply({method="GET",version="HTTP/1.1"},res,true)} catch (e) {failure=e}
        conn.disarm()
        local wire=conn.raw.output()
        T.equal(failure,n==3?"incomplete stream":"stream length exceeded","length mismatch")
        T.equal(wire.slice(wire.find("\r\n\r\n")+4),n==3?"ab":"","excess never sent")
    }
    T.section("byte range selection for streamed representations")
    foreach (item in [["bytes=0-0",0,0],["bytes=-5",95,99],["bytes=7-",7,99],
        ["bytes=13-200",13,99],["bytes=0-999999999999999999999",0,99]]) {
        local pair=S.byteRange(item[0],100)
        T.check(pair[0]==item[1] && pair[1]==item[2],item[0])
    }
    foreach (value in ["bytes=1-0","bytes=-0","bytes=100-","bytes=2-x"])
        T.rejects(@() S.byteRange(value,100),416,"range rejected")
    T.rejects(@() S.byteRange("bytes=0-",0),416,"empty representation")

}
T.run(suite)
