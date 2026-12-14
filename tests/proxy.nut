local GLib=import("GLib")
local S=import(GLib.path_get_dirname(__FILE__)+"/../squeeze.nut")
local proxy=S.ReverseProxy({responseBytes=65536})
local logs="http://127.0.0.1:"+vargv[2], cloud="http://localhost:"+vargv[3]
local reject=function(name,url,options) {
    try {proxy.proxy_host(name,url,options)} catch (_) {return}
    throw "unexpected proxy registration"
}
proxy.proxy_host("logs.example.com",logs,{public=true,bodyBytes=2048})
proxy.proxy_host("cloud.example.com",cloud,{public=true})
proxy.proxy_host("localapp.example.com",cloud,{public=true,preserveHost=false})
reject("bad.example.com",logs,{public=true,preserveHost=1})
proxy.proxy_host("private.example.com",logs,{authenticated=true,permissions=["read"]})
proxy.proxy_host("slow.example.com",logs,{public=true,handlerMs=300})
proxy.proxy_host("down.example.com","http://127.0.0.1:"+vargv[4],{public=true})
proxy.proxy_host("socket.example.com",logs,{public=true,webSockets=true})
proxy.proxy_host("balanced.example.com",[logs,cloud],{public=true,pool=1,healthMs=1000})
proxy.proxy_host("failover.example.com",["http://127.0.0.1:"+vargv[4],logs],{public=true})
proxy.proxy_host("vpn.example.com",cloud,{public=true,allow=["10.8.0.0/24"]})
proxy.proxy_host("limited.example.com",logs,{public=true,allow=["127.0.0.0/8"],
    rates={requestsPerIp={rate=1,burst=1,periodMs=60000}}})
proxy.proxy_host("custom.example.com",logs,{public=true,cookies=false,compression=true,
    security={hsts=3600,csrfOrigins=["https://trusted.example.com"]}})
reject("bad.example.com",logs,{public=true,healthMs=10})
reject("bad.example.com",[],{public=true})
reject("bad.example.com",logs,{public=true,pool=9})
reject("bad.example.com",logs,{public=true,allow=[]})
reject("LOGS.EXAMPLE.COM",cloud,{public=true})
reject("*.example.com",logs,{public=true})
reject("logs.example.com:80",logs,{public=true})
reject("other.example.com",logs,{})
reject("other.example.com",logs+"/path",{public=true})
reject("other.example.com","http://example.com:1234",{public=true})
proxy.authenticate(function(view) {
    if ("x-demo-user" in view.headers && view.headers["x-demo-user"]=="reader")
        return {id="reader",permissions=["read"]}
    return null
})
// Test standard-port authorities without needing permission to bind port 443.
proxy.front.mapHosts(proxy.bindings,443)
foreach (authority in ["logs.example.com","LOGS.example.com:443","cloud.example.com"]) {
    local req={headers={host=authority},method="GET",target="/"}
    proxy.front.checkHost(req)
    local expected=authority=="cloud.example.com"?"cloud.example.com":"logs.example.com"
    if (proxy.front.selectRoute(req).route!=proxy.bindings[expected]) throw "wrong backend"
}
local port=proxy.listen_https(0,{certificate=vargv[0],private_key=vargv[1],http2=vargv.len()>5})
reject("late.example.com",logs,{public=true})
print(port+"\n")
stdout.flush()
proxy.run()
