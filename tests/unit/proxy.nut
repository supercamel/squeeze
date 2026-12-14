// Control upstream packet boundaries while the real front end owns admission,
// output accounting and downstream writes.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local host="example.test", peer="127.0.0.1"
local proxy=S.ReverseProxy({},T.bulkRates)
proxy.proxy_host(host,"http://localhost:8080",{public=true})
local front=proxy.front, route=proxy.bindings[host]
front.mapHosts(proxy.bindings,443)
local head="HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\n", body="a\0\xff"
local exchange=async function(pieces,status=200) {
    local upstream=T.Pipe(pieces)
    local client={connect_async=async function(address) {return upstream}}
    route.handler=@(req,res) proxy.forward(client,route.site,req,res)
    local wire=T.Pipe(["GET / HTTP/1.1\r\nHost: "+host+"\r\nConnection: close\r\n\r\n"])
    await front.handle(S.Stream(wire,front.limits),null)
    local result=wire.output()
    T.equal(result.slice(9,12),status.tostring(),"status")
    T.equal(result.slice(result.find("\r\n\r\n")+4),status==200?body:"","body")
    T.equal(upstream.closes,1,"upstream released once")
    T.equal(front.outputBytes,0,"output budget released")
}
T.run(async function() {
    T.section("a complete reply needs no producer, a partial one still does")
    for (local i=0;i<front.limits.producersPerIp;++i)
        T.check(!front.writers.acquire(peer),"hold producer")
    await exchange([head+body])
    await exchange([head+"a",body.slice(1)],429)
    await exchange([head+body+"extra"],429)
    for (local i=0;i<front.limits.producersPerIp;++i) front.writers.release(peer)

    T.section("informational and final fields at every split")
    local reply="HTTP/1.1 103 Early Hints\r\nX-Interim: yes\r\n\r\n"+head+body
    for (local i=1;i<reply.len();++i) await exchange([reply.slice(0,i),reply.slice(i)])
    await exchange(T.chop(reply,1))
    T.section("validate discarded fields and shared limits")
    foreach (bad in ["\n","\r","\0","\x7f","\xff"]) {
        local invalid="HTTP/1.1 200 OK\r\nServer: x"+bad+"y\r\nContent-Length: 3\r\n\r\n"+body
        await exchange([invalid],502)
        await exchange(T.chop(invalid,1),502)
    }
    await exchange(["HTTP/1.1 103 Early Hints\r\n"+T.repeat("Server: x\r\n",front.limits.headers)+"\r\n"+head+body],502)
    local padding="HTTP/1.1 103 Early Hints\r\nServer: "
    await exchange([padding+T.repeat("x",front.limits.headerBytes-padding.len()-4)+"\r\n\r\n",head+body],502)
})
