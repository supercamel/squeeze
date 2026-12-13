// A real loopback listener with deterministic, simulated accept failures.
// No process needs to exhaust its actual descriptor table.
local GLib=import("GLib"), Gio=import("Gio")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local Listener=class {
    inner=null
    remaining=0
    attempts=0
    closed=0
    constructor(failures) {
        remaining=failures
        inner=Gio.Socket.new(Gio.SocketFamily.ipv4,Gio.SocketType.stream,Gio.SocketProtocol.tcp)
        inner.bind(Gio.InetSocketAddress.new(Gio.InetAddress.new_from_string("127.0.0.1"),0),true)
        inner.listen()
        inner.set_blocking(false)
    }
    function get_fd() {return inner.get_fd()}
    function accept(cancel) {
        if (remaining>0) {
            ++attempts
            --remaining
            throw sqgi.GError("g-io-error-quark",Gio.IOErrorEnum.too_many_open_files,"temporary exhaustion")
        }
        local peer=inner.accept(cancel)
        ++attempts
        return peer
    }
    function close() {++closed;inner.close()}
    function client() {
        local client=Gio.SocketClient.new()
        client.set_enable_proxy(false)
        return client.connect_to_host("127.0.0.1",inner.get_local_address().get_port(),null)
    }
}
local suite=async function() {
    T.section("worker option limits and snapshot")
    foreach (value in [false,null,0,-1,1.5,"64",1073741825])
        T.rejects(@() S.Supervisor(__FILE__,{openFiles=value}),"invalid worker option","type or range")
    foreach (value in [1,2,3,4])
        T.rejects(@() S.Supervisor(__FILE__,{openFiles=value}),"invalid worker budgets","reserved descriptors")
    local huge="x"
    for (local i=0;i<13;++i) huge+=huge
    foreach (env in [null,[],1,{PATH="override"},{APP_="empty"},{APP_test="mixed"},
                     {APP_KEY=1},{APP_KEY="a\x00b"},{APP_KEY=huge},
                     {["APP_A=B"]="bad"},{["APP_1\n"]="bad"}])
        T.rejects(@() S.Supervisor(__FILE__,{workerEnv=env}),"invalid worker environment","worker environment")
    foreach (value in [true,false,null,1,"","anything"])
        T.rejects(@() S.Supervisor(__FILE__,{linuxSandbox=value}),"invalid Linux sandbox mode","policy name")
    if (GLib.DIR_SEPARATOR_S=="\\") {
        T.rejects(@() S.Supervisor(__FILE__,{linuxSandbox="read-only"}),"the syscall sandbox requires Linux","unsupported policy")
        T.rejects(@() S.Supervisor(__FILE__,{openFiles=80}),"openFiles requires Linux","unsupported cap")
    } else {
        local opts={openFiles=80}, supervisor=S.Supervisor(__FILE__,opts)
        opts.openFiles=256
        T.equal(supervisor.options.openFiles,80,"configuration copied")
        supervisor.limit="/bin/true"
        T.rejects(@() supervisor.command(),"empty prlimit output","empty resource report")
        supervisor.limit="/bin/false"
        T.rejects(@() supervisor.command(),"cannot query inherited worker limits","failed resource query")
    }

    T.section("repeated failure isolates only the affected slot")
    local supervisor=S.Supervisor(__FILE__,{quarantineAfter=3,quarantineMs=90000})
    local slot=supervisor.slots[0], t=GLib.get_monotonic_time()/1000
    foreach (i,delay in [250,500,90000]) {
        supervisor.retry(slot,t)
        T.equal(slot.next,t+delay,"retry pause")
        T.equal(supervisor.quarantined(),i==2?1:0,"quarantine status")
        T.equal(supervisor.slots[1].next,0,"independent sibling")
        t=slot.next
    }
    supervisor.retry(slot,t)
    T.equal(slot.next,t+250,"retry delay reset")
    T.rejects(@() S.Supervisor(__FILE__,{quarantineMs=999}),"invalid worker budgets","quarantine minimum")
    T.section("nonblocking sibling races leave the watch active")
    local socket=Listener(0), app=S.Server(), listener=S.WorkerListener(app,socket,null,null)
    listener.start()
    local id=listener.watch
    for (local i=0;i<20;++i) {
        T.check(listener.incoming(),"empty nonblocking accept")
        T.check(listener.watch==id && listener.delay==50,"no timer on race")
    }
    T.check(!app.security_events().len(),"no spurious overload")
    listener.stop()

    T.section("worker accept retry and stop while waiting")
    foreach (failures in [1,2,3]) foreach (shutdown in [true,false]) {
        local raw=Listener(failures), server=S.Server(), calls=0
        server.get("/",{public=true,bodyBytes=0},function(req,res){++calls;res.text("ok")})
        local worker=S.WorkerListener(server,raw,null,null)
        server.services.append({worker=worker})
        worker.start()
        local client=raw.client()
        client.get_output_stream().write_bytes(GLib.Bytes.new("GET / HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n"),null)
        await T.until(@() raw.attempts>=failures,"scheduled retries")
        T.equal(raw.attempts,failures,"one accept per retry")
        T.equal(worker.delay,50<<failures,"exponential delay")
        T.equal(server.security_events().len(),failures,"one event per failure")
        if (shutdown) {
            server.stop()
            await sqgi.sleep((50<<(failures-1))+15)
            T.check(raw.attempts==failures && !calls,"no accept after stop")
        } else {
            await T.until(@() calls==1 && !server.active.len(),"accepted after retries")
            local bytes=await client.get_input_stream().read_bytes_async(4096,0)
            T.check(bytes.get_data().find("HTTP/1.1 200 ")==0,"successful response")
            T.equal(raw.attempts,failures+1,"one successful accept")
            T.equal(worker.delay,50,"delay restored")
            server.stop()
        }
        server.stop()
        T.check(worker.watch==null && raw.closed==1,"exactly one close")
        client.close(null)
    }

    T.section("persistent accept errors cap the retry delay")
    local failing=Listener(7), owner=S.Server(), retry=S.WorkerListener(owner,failing,null,null)
    owner.services.append({worker=retry})
    retry.start()
    local queued=failing.client()
    foreach (i,expected in [100,200,400,800,1000,1000]) {
        await T.until(@() failing.attempts>=i+1,"next accept attempt")
        T.equal(retry.delay,expected,"retry ceiling")
    }
    owner.stop()
    queued.close(null)
}
T.run(suite)
