// Keep the main loop still between accepts. A socket can already be closed
// while GIO's close completion is queued behind the next incoming connection.
local GLib=import("GLib"), Gio=import("Gio")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local listener=Gio.SocketListener.new()
local addr=Gio.InetSocketAddress.new(Gio.InetAddress.new_from_string("127.0.0.1"),0)
local bound=listener.add_address(addr,Gio.SocketType.stream,Gio.SocketProtocol.tcp,null)
local client=Gio.SocketClient.new()
client.set_enable_proxy(false)
client.set_timeout(3)
local function pair() {
    local peer=client.connect_to_host("127.0.0.1",bound.get_port(),null)
    return [peer,listener.accept(null)[0]]
}
local payload=GLib.Bytes.new("!")
local Server=class extends S.DevelopmentServer {
    last=null
    wrapper=null
    function serve(conn,cert) {
        last=conn
        // Complete a small write before returning to the real shutdown path.
        conn.output.write_bytes(payload,null)
        if (wrapper) conn.attach(wrapper)
    }
}
local suite=async function() {
    T.section("completed TCP connections release capacity before the next accept")
    foreach (options in [[{connections=1},{}],[{connections=2},{connectionsPerIp=1}]]) {
        local app=Server(options[0],options[1]), sockets=[]
        for (local i=0;i<3;++i) {
            local ends=pair(), raw=ends[1]
            sockets.append(raw)
            app.accept(raw,null)
            T.check(app.last && app.last.raw==raw,"accepted replacement "+i)
            T.check(raw.get_socket().is_closed() && !app.active.len() &&
                    !app.rate_stats().activePeers,"closed socket released "+i)
            T.check(app.last.expired && app.last.timer==null && app.last.onAbort==null,
                    "connection cleaned up "+i)
            local input=ends[0].get_input_stream()
            T.equal(input.read_bytes(1,null).get_data(),"!","final write")
            T.equal(input.read_bytes(1,null).get_size(),0,"EOF")
            ends[0].close(null)
        }
        // Keep a replacement open while the previous completions run.
        local next=pair()
        next[1].set_graceful_disconnect(true)
        app.accept(next[1],null)
        T.check(app.last.raw==next[1] && app.last in app.active,"new slot occupied")
        foreach (raw in sockets) await T.until(@() raw.is_closed(),"GIO close completion")
        local stats=app.rate_stats()
        T.check(stats.connectionsAccepted==4 && !stats.connectionsRejected &&
                stats.activePeers==1 && app.last in app.active,"late completions leave the new slot intact")
        T.equal(next[0].get_input_stream().read_bytes(1,null).get_data(),"!","replacement write")
        next[0].close(null)
        await T.until(@() !app.active.len(),"release replacement")
        T.equal(app.rate_stats().activePeers,0,"peer released")
        app.stop()
    }

    T.section("open sockets stay charged during graceful and wrapped shutdown")
    foreach (graceful in [true,false]) {
        local app=Server({connections=2},{connectionsPerIp=1}), ends=pair(), raw=ends[1]
        local gate=sqgi.Task()
        if (graceful) raw.set_graceful_disconnect(true)
        else app.wrapper=class extends T.Pipe {
            function close_async(priority) {return gate}
        }()
        app.accept(raw,null)
        T.check(app.active.len()==1 && app.last.pendingControl && !raw.get_socket().is_closed(),
                "shutdown still in progress")
        local extra=pair()
        app.accept(extra[1],null)
        T.check(extra[1].get_socket().is_closed() && app.rate_stats().connectionsRejected==1,
                "enforce the limit until shutdown finishes")
        extra[0].close(null)
        T.equal(ends[0].get_input_stream().read_bytes(1,null).get_data(),"!","write before close")
        ends[0].close(null)
        if (!graceful) gate.resolve(true)
        await T.until(@() !app.active.len(),"release after shutdown")
        T.check(!app.rate_stats().activePeers && app.last.timer==null &&
                raw.get_socket().is_closed(),"finished shutdown")
        app.stop()
    }
    listener.close()
}
T.run(suite)
