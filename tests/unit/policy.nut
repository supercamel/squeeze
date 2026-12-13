local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local suite=async function() {
    T.section("configuration validation before binding or changing routes")
    local app=S.Server({},T.bulkRates), noop=function(req,res){}
    T.rejects(@() S.Server([]),"expected a table of limits","server options")
    foreach (bad in [null,false,"",[],1]) {
        T.rejects(@() app.websocket("/",noop,bad),"expected an options table","socket options")
        T.rejects(@() app.listen_https(0,bad),"expected an options table","TLS options")
    }
    foreach (flag in [null,0,1,"true","false",[],{}]) {
        T.rejects(@() app.websocket("/",noop,{requireOrigin=flag}),"invalid option: requireOrigin","origin flag")
        foreach (key in ["http2","http3","http_2","tls"]) {
            local opts={certificate="certificate",private_key="key"}
            opts[key]<-flag
            T.rejects(@() app.listen_https(0,opts),"invalid option: "+key,"protocol flag")
        }
    }
    foreach (opts in [{},{certificate="crt"},{private_key="key"}])
        T.rejects(@() app.listen_https(0,opts),"missing TLS credentials","credentials")
    foreach (name in ["","a\x00"+"b","\x00"]) {
        local reason=name.len()?"embedded NUL in configuration":"expected nonempty string"
        T.rejects(@() app.listen_https(0,{certificate=name,private_key="key"}),reason,"certificate")
        T.rejects(@() app.listen_https(0,{certificate="crt",private_key=name}),reason,"private key")
        T.rejects(@() app.listen(0,name),reason,"address")
    }
    foreach (key in ["origins","protocols","origin","requireOrigins"]) {
        local opts={}
        opts[key]<-"https://example.test"
        T.rejects(@() app.websocket("/",noop,opts),"invalid option: "+key,key)
    }
    foreach (origin in ["*","https://","example.test","//origin","https://a/b","http://a:0","https://a?x"])
        T.rejects(@() app.websocket("/",noop,{origins=[origin]}),"invalid WebSocket origin",origin)
    foreach (protocol in ["","a b",true,1,"a,b"])
        T.rejects(@() app.websocket("/",noop,{protocols=[protocol]}),"invalid subprotocol","token")
    T.check(!app.sockets.len() && !app.services.len(),"no partial setup")
    local options={origins=["https://example.test","http://[::1]:8080"],protocols=["chat"],requireOrigin=true}
    app.websocket("/",noop,options)
    options.origins.clear()
    options.protocols[0]="other"
    T.check(app.sockets["/"].origins.len()==2 && app.sockets["/"].protocols[0]=="chat","snapshot")

    T.section("exact authority matching and atomic policy changes")
    local names=["Example.Test","[::1]:443","127.0.0.1:8080"]
    app.allow_hosts(names)
    names.append("other.test")
    foreach (bad in [[],null,false,"example.test",{}])
        T.rejects(@() app.allow_hosts(bad),"expected a nonempty host list","host list")
    foreach (bad in ["","*","a:","a:0","a:65536","[::1","a/b","a\x00"+"b",false,42,null])
        T.rejects(@() app.allow_hosts(["other.test",bad]),"invalid host","host element")
    local calls=0
    app.use(function(req,res){++calls;return true})
    app.post("/",function(req,res){res.text("ok")})
    foreach (host in ["example.test","EXAMPLE.test","[::1]:443","127.0.0.1:8080","example.test:80",
                      "other.test","x.example.test","example.test.","[::1]","127.0.0.1"]) {
        local ok=["example.test","[::1]:443","127.0.0.1:8080"].find(host.tolower())!=null
        local head="POST / HTTP/1.1\r\nHost: "+host+"\r\nOrigin: http://"+host+"\r\nX-Forwarded-Host: example.test\r\n"+
            "Expect: 100-continue\r\nContent-Length: 1\r\n\r\n"
        for (local splitAt=1;splitAt<head.len();++splitAt) {
            local pipe=T.Pipe([head.slice(0,splitAt),head.slice(splitAt),"x"]), before=calls
            await app.handle(S.Stream(pipe,app.limits),null)
            local prefix=ok?"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200":"HTTP/1.1 421 Misdirected Request"
            T.check(pipe.output().find(prefix)==0 && pipe.pos==(ok?3:2) &&
                    calls==before+(ok?1:0),host+" at "+splitAt)
        }
    }
    local req=S.parseHead(["GET / HTTP/1.0"],app.limits)
    T.rejects(@() app.checkHost(req),421,"missing authority on HTTP/1.0")
    S.Server().checkHost(req)
}
T.run(suite)
