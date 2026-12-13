// Exercise the parser and encoder without opening sockets.
local GLib=import("GLib")
local S=import(GLib.path_get_dirname(__FILE__)+"/../squeeze.nut")
local count=0
local check=function(ok,what) {
    if (!ok) throw "FAILED: "+what
    ++count
}
check(S==import(GLib.path_get_dirname(__FILE__)+"/.././squeeze.nut"),"module identity")
local rejects=function(fn,status=null) {
    try {fn()}
    catch (e) {
        if (status!=null && (typeof e!="table" || !("httpError" in e) || e.httpError!=status))
            throw "unexpected error for case "+count+": "+e
        ++count
        return
    }
    throw "expected rejection for case "+count
}
local parse=function(lines,limits={}) {return S.parseHead(lines,S.limits(limits))}
local head=function(extra=[],line="GET / HTTP/1.1",limits={}) {
    local lines=[line,"Host: example.test"]
    lines.extend(extra)
    return parse(lines,limits)
}
local req=head(["Content-Length: 003","X-Test:\t value \t"],"POST /a%20b?q=a%2Fb&z=2 HTTP/1.1")
check(req.path=="/a%20b" && req.query=="q=a%2Fb&z=2","raw URI")
check(req.headers["x-test"]=="value" && req.length==3 && req.keep,"header normalization")
check(!parse(["GET / HTTP/1.0"]).keep,"1.0 closes")
check(!head(["Connection: Keep-Alive, CLOSE"]).keep,"close wins")
check(head(["Transfer-Encoding: ChUnKeD"]).chunked,"chunked")
check(head(["Accept: a","accept:b"]).headers.accept=="a,b","list combination")
check(head([],"OPTIONS * HTTP/1.1").path=="*","asterisk")
check(head([],"PATCH /x HTTP/1.1").method=="PATCH","method")
check(head(["Content-Length: 8"],"POST / HTTP/1.1",{bodyBytes=8}).length==8,"length boundary")
check(head([],"GET / HTTP/1.1",{headerBytes=38}).path=="/","header boundary")
foreach (host in ["localhost","example.com:443","127.0.0.1","[::1]:8080","[2001:db8::1]","a.b."])
    check(parse(["GET / HTTP/1.1","host:"+host]).headers.host==host,"host")
foreach (host in ["",":80","[invalid]","[::1","[127.0.0.1]","foo bar","user@host","foo/",
                   ".x","foo..bar","-bad","bad-","bad-:9","host:","a:0","a:+1","a:65536","host:2:3"])
    rejects(@() parse(["GET / HTTP/1.1","Host:"+host]),400)
foreach (bad in ["","GET"," GET / HTTP/1.1","G(ET / HTTP/1.1","GET  HTTP/1.1",
                  "GET * HTTP/1.1","GET /#a HTTP/1.1","GET /a\\b HTTP/1.1","GET /% HTTP/1.1",
                  "GET /%zz HTTP/1.1","GET /%00 HTTP/1.1","GET /a/%2F HTTP/1.1",
                  "GET /../b HTTP/1.1","GET /%2e./ HTTP/1.1","GET /a/.. HTTP/1.1",
                  "GET /<tag> HTTP/1.1","GET http://host/ HTTP/1.1","GET /\t HTTP/1.1"])
    rejects(@() head([],bad),400)
rejects(@() parse(["GET / HTTP/1.1"]),400)
rejects(@() head([],"GET / HTTP/2.0"),505)
rejects(@() head([],"GET /ab HTTP/1.1",{targetBytes=2}),414)
rejects(@() head([],"GET / HTTP/1.1",{headerBytes=37}),431)
rejects(@() head(["X: 2"],"GET / HTTP/1.1",{headers=1}),431)
foreach (h in ["Host: other","NoColon",":value"," X: folded","Bad Name: a","Bad : a",
               "X: bad\r","X:\n","X:\x00","X:\x7f","X:\xff","Content-Length:",
               "Content-Length: +1","Content-Length: -1","Content-Length: 1, 1",
               "Content-Length: 1.0","Transfer-Encoding: gzip","Transfer-Encoding: chunked, chunked",
               "Transfer-Encoding: ,chunked","Trailer: X","Connection: ,","Connection: content-length",
               "Connection: upgrade","Upgrade: websocket"])
    rejects(@() head([h]),400)
foreach (pair in [["Content-Length: 0","content-length: 0"],["Transfer-Encoding: chunked","Content-Length: 1"],
                  ["Transfer-Encoding: chunked","transfer-encoding: chunked"],["Cookie: a","Cookie: b"]])
    rejects(@() head(pair),400)
rejects(@() head(["Transfer-Encoding: chunked"],"POST / HTTP/1.0"),400)
rejects(@() head(["Expect: something"]),417)
rejects(@() head(["Content-Length: 1048577"]),413)
rejects(@() head(["Content-Length: 92233720368547758080"]),413)
rejects(@() S.number("FFFFFFFFFFFFFFFF",16,1024),413)
check(S.number("Aa",16,170)==170,"hex")
foreach (opts in [{connections=0},{bogus=1},{idleMs=-1},{bodyBytes=1.5}]) rejects(@() S.limits(opts))
// Every octet in a field name and value, including NUL and the high bit.
for (local c=0;c<256;++c) {
    local ch=format("%c",c)
    local ok=(c>=33 && c<=126 && "()<>@,;:\\\"/[]?={}".find(ch)==null)
    check(S.token(ch)==ok,"token "+c)
    if (c==9 || (c>=32 && c<=126)) check(head(["X: a"+ch+"b"]).headers.x.len()==3,"value "+c)
    else rejects(@() head(["X: a"+ch+"b"]),400)
}
local serialize=@(r) S.serialize(r,"HTTP/1.1",true,S.defaults)
check(serialize(S.Response().text("a\x00"+"b")).find("Content-Length: 3")!=null,"binary length")
check(serialize(S.Response().status(204)).find("Content-Length")==null,"no content")
check(serialize(S.Response().status(304)).find("Content-Length")==null,"not modified")
check(serialize(S.Response().header("Set-Cookie","a=1").header("Set-Cookie","b=1")).find("b=1")!=null,"cookies")
foreach (name in ["X\r\nY","",":","Content-Length","TRANSFER-ENCODING","Connection","Upgrade","Trailer"])
    rejects(@() serialize(S.Response().header(name,"test")))
foreach (value in ["a\r","a\n","a\x00","\x7f"]) rejects(@() serialize(S.Response().header("X",value)))
foreach (code in [99,101,600,"200",204,304,205]) rejects(@() serialize(S.Response().status(code).text("body")))
rejects(@() serialize(S.Response().header("Test","a").header("test","b")))
rejects(@() S.serialize(S.Response().text("ab"),"HTTP/1.1",true,S.limits({responseBytes=1})))
check(S.concat(["a","b","\x00","c","d"])=="ab\x00"+"cd","binary join")
check(S.acceptKey("dGhlIHNhbXBsZSBub25jZQ==")=="s3pPLMBiTxaQ9kYGzzhZRbK+xOo=","RFC 6455 handshake")
foreach (key in ["","x","########################","AAAAAAAAAAAAAAAAAAAAAAAA","AAAAAAAAAAAAAAAAAAAAAB=="])
    rejects(@() S.acceptKey(key),400)
foreach (v in ["","\x00","\x7f","\xc2\x80","\xe0\xa0\x80","\xf4\x8f\xbf\xbf","🐿"])
    check(S.utf8(v),"valid UTF-8")
foreach (v in ["\x80","\xff","\xc1\x80","\xe0\x9f\x80","\xed\xa0\x80","\xf4\x90\x80\x80","\xf5","\xc2","\xe1\x80","\xf0\x90\x80"])
    check(!S.utf8(v),"invalid UTF-8")
foreach (n in [0,1,125,126,127,255,256,65535,65536]) {
    local data="x"
    while (data.len()<n) data+=data
    data=data.slice(0,n)
    check(S.frame(2,data).len()==n+(n<126?2:n<65536?4:10),"frame length "+n)
}
print("PASS "+count+" unit checks\n")
