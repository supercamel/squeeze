local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local byte=@(n) format("%c",n)
local u16=@(n) byte(n/256)+byte(n%256)
// Fixed, short masked frames for the in-memory reader.
local frame=function(op,data,final=true) {
    if (data.len()>125) throw "fixture uses short frames only"
    local key="abcd", wire=byte(op+(final?128:0))+byte(128+data.len())+key
    foreach (i,c in data) wire+=byte(c^key[i%4])
    return wire
}
local suite=async function() {
    T.section("WebSocket origins, protocols and upgrade response")
    local required=["Connection: keep-alive, Upgrade","Upgrade: WebSocket",
        "Sec-WebSocket-Version: 13","Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=="]
    foreach (requireOrigin in [true,false]) foreach (allowed in [[],["https://example.test"]])
    foreach (origin in [null,"https://example.test","https://other.test"])
    foreach (protocols in [[],["events","chat"]]) foreach (offered in [null,"other","chat, events","chat","Chat"]) {
        local route={requireOrigin=requireOrigin,origins=allowed,protocols=protocols}
        local headers=clone required
        if (origin) headers.append("Origin: "+origin)
        if (offered) headers.append("Sec-WebSocket-Protocol: "+offered)
        local req=T.parse("/ws",headers)
        local label="origin="+origin+" offer="+offered+" require="+requireOrigin
        if (origin==null?requireOrigin:allowed.find(origin)==null)
            T.rejects(@() S.handshake(req,route),403,label)
        else if (protocols.len() && offered!="chat, events" && offered!="chat")
            T.rejects(@() S.handshake(req,route),400,label)
        else {
            local response=S.handshake(req,route)
            local selected=protocols.len()?(offered=="chat"?"chat":"events"):null
            T.check(response.find("HTTP/1.1 101 ")==0 && response.slice(-4)=="\r\n\r\n" &&
                (selected?response.find("Sec-WebSocket-Protocol: "+selected+"\r\n")!=null:
                          response.find("Sec-WebSocket-Protocol:")==null),label)
        }
    }
    T.section("fragment reassembly with interleaved control frames")
    foreach (payload in ["","a\x00"+"b","café 🐿","𐀀😎","hello","\xff\x80\x00"]) {
        local binary=payload.len()>0 && payload[0]==255
        for (local i=0;i<=payload.len();++i) {
            local wire=frame(binary?2:1,payload.slice(0,i),false)+frame(9,"ping")+frame(10,"pong")+
                       frame(0,payload.slice(i))+frame(1,"next")
            for (local width=1;width<=wire.len();++width) {
                local stream=T.stream(T.chop(wire,width),{},width), ws=S.WebSocket(stream)
                local first=await ws.receive(), second=await ws.receive()
                stream.disarm()
                T.check(first!=null && first.data==payload && first.binary==binary &&
                        second.data=="next" && !second.binary && stream.raw.output()=="\x8a\x04"+"ping",
                        "length="+payload.len()+" split="+i+" width="+width)
            }
        }
    }
    T.section("control lengths and close handshake")
    for (local size=0;size<=125;++size) {
        local ping=T.repeat("p",size)
        local stream=T.stream([frame(9,ping)+frame(8,"")]), ws=S.WebSocket(stream)
        local result=await ws.receive()
        await ws.close()
        local again=await ws.receive()
        stream.disarm()
        T.check(result==null && again==null && ws.closed && !ws.reading &&
                stream.raw.output()==byte(138)+byte(size)+ping+byte(136)+byte(0),size)
    }
    foreach (code in [999,1000,1001,1002,1003,1004,1005,1006,1007,1008,1009,1010,1011,1012,1013,
                      1014,1015,1016,2000,2999,3000,4000,4999,5000,65535]) {
        local ok=[1000,1001,1002,1003,1007,1008,1009,1010,1011,1012,1013,1014,3000,4000,4999].find(code)!=null
        local payload=u16(code)+"hello"
        local stream=T.stream([frame(8,payload)]), ws=S.WebSocket(stream)
        local result=await ws.receive()
        stream.disarm()
        T.check(result==null && ws.closed && stream.raw.output()==S.frame(8,ok?payload:u16(1002)),code)
        local out=T.stream([]), server=S.WebSocket(out), error=null
        try {await server.close(code,"hello")} catch (e) {error=e}
        T.check(ok?server.closed && out.raw.output()==S.frame(8,payload):
                   !server.closed && error=="invalid close" && !out.raw.output().len(),code)
    }
    T.section("shared WebSocket rate limits and control frames")
    foreach (op in [1,2,8,9,10]) foreach (width in [1,2,16,128]) {
        local now=0, limiter=S.RateLimiter({messagesPerIp={rate=1,burst=1}},@() now)
        local conn=T.stream(T.chop(frame(1,"a",false)+frame(0,"b")+frame(op,""),width))
        local ws=S.WebSocket(conn,limiter)
        local msg=await ws.receive()
        T.check(msg.data=="ab" && limiter.stats().messagesAccepted==1,"one fragmented message")
        local done=await ws.receive()
        conn.disarm()
        T.check(done==null && ws.closed && conn.raw.output()==S.frame(8,op==8?"":u16(1008)) &&
                limiter.stats().messagesRejected==(op==8?0:1),"close or rate decline "+op)
        local next=T.stream([frame(1,"another")]), second=S.WebSocket(next,limiter)
        local result=await second.receive()
        next.disarm()
        T.check(result==null && next.raw.output()==S.frame(8,u16(1008)),"shared across sockets")
        now=1000000
        T.check(limiter.message(conn.peer),"refill")
    }
    local limiter=S.RateLimiter({messages={rate=1,burst=1}},@() 0)
    T.check(limiter.message("a") && !limiter.message("b"),"global message allowance")
    T.section("payload budgets across WebSocket fragments and replies")
    foreach (direction in ["upload","download"]) {
        local r=S.RateLimiter({[direction+"PerIp"]={rate=1,burst=2}},@() 0)
        local c=T.stream([frame(1,"ab",false)+frame(0,"c")]), channel=S.WebSocket(c,r)
        if (direction=="upload") {
            local data=await channel.receive()
            T.check(data==null && channel.closed && c.raw.output()==S.frame(8,u16(1008)),"fragment budget")
        } else {
            await channel.send("ab")
            local denied=false
            try {await channel.send("c")} catch (e) {denied=e.wsError==1008}
            T.check(denied && channel.closed && c.raw.output()==S.frame(1,"ab")+S.frame(8,u16(1008)),"outbound")
        }
        c.disarm()
        T.equal(r.stats()[direction+"Bytes"],2,"charged once")
    }
    T.section("outgoing message and close limits")
    foreach (size in [0,1,2,122,123,124,125,126,127,128,129]) {
        local data=T.repeat("y",size), stream=T.stream([],{messageBytes=125}), ws=S.WebSocket(stream)
        local error=null
        try {await ws.send(data)} catch(e) {error=e}
        T.check(size>125?error=="invalid message":stream.raw.output()==S.frame(1,data),size)
        error=null
        try {await ws.close(1000,data)} catch(e) {error=e}
        T.check(size>123?error=="invalid close" && !ws.closed:ws.closed,size)
    }
}
T.run(suite)
