// Compare entire persistent exchanges with a wire transcript independent of
// the production serializer. Every sequence runs as one input and segmented.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local depth=GLib.getenv("SQUEEZE_LONG")=="1"?4:3
local fixed="Thu, 01 Jan 1970 00:00:00 GMT"
local common="HTTP/1.1\r\nHost: example.test\r\nOrigin: http://example.test\r\n"
local binary="a\x00"+"b\xff"
local text="Content-Type: text/plain; charset=utf-8\r\n"
local bytes="Content-Type: application/octet-stream\r\n"
local baseline="Cache-Control: no-store\r\nX-Frame-Options: DENY\r\n"+
    "Content-Security-Policy: default-src 'self'; base-uri 'none'; object-src 'none'; form-action 'self'; frame-ancestors 'none'\r\n"+
    "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n"+
    "Cross-Origin-Resource-Policy: same-origin\r\nCross-Origin-Opener-Policy: same-origin\r\n"
local cases=[
    ["GET /a "+common+"\r\n","200 OK",text+"Content-Length: 1\r\n","a"],
    ["HEAD /a "+common+"\r\n","200 OK",text+"Content-Length: 1\r\n",""],
    ["POST /b "+common+"Content-Length: 4\r\n\r\n"+binary,"200 OK",bytes+"Content-Length: 4\r\n",binary],
    ["POST /b "+common+"Transfer-Encoding: chunked\r\n\r\n1\r\nx\r\n1\r\ny\r\n0\r\n\r\n",
        "200 OK",bytes+"Content-Length: 2\r\n","xy"],
    ["GET /c "+common+"\r\n","204 No Content","",""],
    ["GET /d "+common+"\r\n","200 OK",bytes+"Transfer-Encoding: chunked\r\n",
        "4\r\n"+binary+"\r\n1\r\nz\r\n0\r\n\r\n"],
    ["GET /e "+common+"\r\n","403 Forbidden","Content-Length: 0\r\n",""],
    ["POST /b "+common+"Expect: 100-continue\r\nContent-Length: 1\r\n\r\np","200 OK",
        bytes+"Content-Length: 1\r\n","p","HTTP/1.1 100 Continue\r\n\r\n"]
]
local app=S.DevelopmentServer({requests=depth},T.bulkRates)
local dispatched=0
app.use(function(req,res) {
    ++dispatched
    res.header("Date",fixed)
    if (req.path=="/e") {res.status(403);return false}
    return true
})
app.get("/a",function(req,res){res.text("a")})
app.post("/b",function(req,res){res.bytes(req.body)})
app.get("/c",function(req,res){res.status(204)})
app.get("/d",function(req,res){
    res.stream(async function(write){await write(binary);await write("z")})
})
local suite=async function() {
    T.section("ordered "+depth+"-request pipelines, coalesced and split")
    local size=1
    for (local i=0;i<depth;++i) size*=cases.len()
    for (local seq=0;seq<size;++seq) {
        local input="", expected="", digits=seq, label=""
        for (local j=0;j<depth;++j) {
            local k=digits%cases.len(), entry=cases[k]
            label+=k
            digits=digits/cases.len()
            input+=entry[0]
            if (entry.len()==5) expected+=entry[4]
            expected+="HTTP/1.1 "+entry[1]+"\r\nDate: "+fixed+"\r\n"
            local at=entry[2].find("Content-Type:")==0?entry[2].find("\r\n")+2:0
            expected+=entry[2].slice(0,at)+baseline+entry[2].slice(at)
            if (j==depth-1) expected+="Connection: close\r\n"
            expected+="\r\n"+entry[3]
        }
        // The extra request must stay unread when this connection reaches its cap.
        input+=cases[0][0]
        foreach (splitIO in [false,true]) {
            local pipe=T.Pipe(splitIO?T.chop(input,5+seq%29):[input],splitIO?19+seq%91:32768)
            local conn=S.Stream(pipe,app.limits)
            dispatched=0
            await app.handle(conn,null)
            local actual=pipe.output()
            T.check(dispatched==depth && actual==expected && conn.expired && pipe.closes==1 && pipe.shutdowns==1 &&
                    !app.handlers && conn.timer==null,label+" segmented="+splitIO)
        }
        if (seq%32==31) await sqgi.sleep(0)
    }
}
T.run(suite,180000)
