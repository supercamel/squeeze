// Cross-platform process test. The real supervisor and clients share one
// GLib main loop. Only the two workers handle the loopback HTTP requests.
local GLib=import("GLib"), Gio=import("Gio")
local S=import(GLib.path_get_dirname(__FILE__)+"/../squeeze.nut")
if (S.isWorker()) {
    if (GLib.getenv("APP_TEST_VALUE")!="explicit" || GLib.getenv("APP_TEST_PRIVATE")!=null ||
        GLib.getenv("SQUEEZE_PARENT_ONLY")!=null) throw "worker environment mismatch"
    local server=S.StandaloneServer().allow_loopback()
    // The same route needs an ordinary file read on both operating systems.
    local source=server.open_file(__FILE__,16384)
    server.get("/",{public=true,bodyBytes=0},async function(req,res){
        local data=await source.read()
        if (data.len()) res.text("worker reply")
    })
    S.worker(server)
    return
}
GLib.setenv("SQUEEZE_PARENT_ONLY","private",true)
GLib.setenv("APP_TEST_PRIVATE","private",true)
local env={APP_TEST_VALUE="explicit"}
local pool=S.Supervisor(__FILE__,{workers=2,watchdogMs=15000,graceMs=3000,workerEnv=env})
env.APP_TEST_VALUE="changed"
if (GLib.getenv("SQUEEZE_PARENT_ONLY")!="private") throw "parent environment changed"
local port=pool.listen(0)
local request=async function() {
    local client=Gio.SocketClient.new()
    client.set_enable_proxy(false)
    client.set_timeout(5)
    local conn=await client.connect_to_host_async("127.0.0.1",port)
    local query="GET / HTTP/1.1\r\nHost: localhost:"+port+"\r\nConnection: close\r\n\r\n"
    local n=await conn.get_output_stream().write_bytes_async(GLib.Bytes.new(query),0)
    if (n!=query.len()) throw "short request"
    local reply=""
    while (reply.len()<65536) {
        local chunk=await conn.get_input_stream().read_bytes_async(4096,0)
        if (!chunk.get_size()) break
        reply+=chunk.get_data()
    }
    conn.close(null)
    if (!startswith(reply,"HTTP/1.1 200 ") || !endswith(reply,"\r\n\r\nworker reply"))
        throw "unexpected worker reply"
}
local run=async function() {
    while (!pool.ready()) await sqgi.sleep(25)
    await request()
    local old=pool.slots[0].child, sibling=pool.slots[1].child
    old.force_exit()
    while (pool.slots[0].child==old || !pool.ready()) await sqgi.sleep(25)
    if (pool.slots[1].child!=sibling || pool.restarts!=1) throw "incorrect worker replacement"
    await request()
}
local failure="worker pool timeout"
local timer=sqgi.timeout_add(40000,function(){pool.stop();return false})
run().then(function(_){failure=null;pool.stop()},function(e){failure=e;pool.stop()})
pool.run()
if (failure!=null) throw failure
sqgi.source_remove(timer)
foreach (slot in pool.slots) if (slot.child) throw "worker still running after shutdown"
print("PASS shared listener, replacement and shutdown\n")
