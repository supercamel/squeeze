local GLib=import("GLib"), Gio=import("Gio")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S

local suite=async function() {
    T.section("transport policy and explicit opt-in for non-loopback HTTP")
    local server=S.DevelopmentServer()
    foreach (floor in ["1.2","1.3"]) {
        foreach (name,version in Gio.TlsProtocolVersion)
            T.equal(S.acceptsTLS(version,floor),name=="tls_1_3" || (floor=="1.2" && name=="tls_1_2"),name)
        foreach (unknown in [-1,6,999,null]) T.check(!S.acceptsTLS(unknown,floor),"unknown version")
    }
    foreach (bad in ["","1.1","1.4","TLS1.3","1.3 ",13,null]) {
        local options={certificate="unused",private_key="unused",minTls=bad}
        T.rejects(@() server.listen_https(0,options),typeof bad=="string"?"invalid minimum TLS version":
                  "invalid option: minTls","invalid version")
    }
    foreach (value in ["127.0.0.1","127.0.0.2","::1"])
        server.checkListener(Gio.InetAddress.new_from_string(value),false)
    foreach (addr in ["192.0.2.1","2001:db8::1","0.0.0.0","::"]) {
        local ip=Gio.InetAddress.new_from_string(addr), app=S.DevelopmentServer()
        if (ip.get_is_any()) {
            T.rejects(@() app.checkListener(ip,true),"call allow_hosts before binding a wildcard address",addr)
            app.allow_hosts(["example.test"])
        }
        app.checkListener(ip,true)
        T.rejects(@() app.checkListener(ip,false),"non-loopback HTTP requires allowPublicHttp",addr)
        app.security({allowPublicHttp=true})
        app.checkListener(ip,false)
    }
    T.section("capacity, peer isolation, cleanup and snapshots")
    for (local n=1;n<=8;++n) for (local rounds=1;rounds<=8;++rounds) {
        local pool=S.Slots(2*n+1,n)
        for (local r=0;r<rounds;++r) {
            foreach (peer in ["left","right"]) {
                for (local i=0;i<n;++i) T.equal(pool.acquire(peer),0,"reserved")
                T.equal(pool.acquire(peer),429,"peer cap")
            }
            T.equal(pool.acquire("last"),0,"spare")
            T.equal(pool.acquire("overflow"),503,"server cap")
            local snapshot=pool.stats()
            T.equal(snapshot.peers,3,"only admitted peers tracked")
            pool.release("last")
            for (local i=0;i<n;++i) foreach (peer in ["right","left"]) pool.release(peer)
            T.equal(snapshot.active,2*n+1,"independent snapshot")
            T.equal(pool.stats().active,0,"all returned")
            T.equal(pool.stats().peers,0,"empty rows deleted")
            T.equal(pool.stats().peerRejected,2*(r+1),"peer totals")
            T.equal(pool.stats().serverRejected,r+1,"server totals")
            T.rejects(@() pool.release("last"),"unowned capacity","double release")
        }
    }
    T.section("handshake reservations roll back on rate rejection")
    local app=S.Server({handshakesPerIp=1},{handshakesPerIp={rate=1,burst=1,periodMs=60000}})
    local ip="127.0.0.1"
    T.check(app.admitPeer(ip,true),"admitted")
    T.check(!app.admitPeer(ip,true),"concurrency")
    T.equal(app.work_stats().handshakes.active,1,"original retained")
    app.handshakes.release(ip)
    app.rates.close(ip)
    T.check(!app.admitPeer(ip,true),"rate")
    T.equal(app.work_stats().handshakes.active,0,"rollback")
    T.check(app.admitPeer(ip,false),"plaintext bypasses TLS quota")
    app.rates.close(ip)

    T.section("in-flight handshake cancellation owns exactly one close")
    foreach (reason in ["timeout","abort","stop"]) {
        local owner=S.Server(), pipe=T.Pipe(), conn=S.Stream(pipe,owner.limits,ip)
        local task=sqgi.Task(), cancelled=false, releases=0
        task.catch(function(err){cancelled=typeof err=="table" && "__cancelled" in err && err.__cancelled})
        T.check(owner.admitPeer(ip,true),"reserve handshake")
        owner.active[conn]<-true
        local job=conn.control(task).catch(function(e){return e})
        conn.onAbort=function(){++releases;owner.release(conn)}
        conn.arm(5000)
        if (reason=="timeout") conn.timeout()
        else if (reason=="stop") owner.stop()
        else conn.abort()
        await T.until(@() cancelled,"task cancellation "+reason)
        conn.timeout()
        conn.abort()
        owner.finishHandshake(conn)
        owner.release(conn)
        local result=await job
        T.check(result.__cancelled,"control task settled")
        T.check(!owner.active.len() && !owner.work_stats().handshakes.active,"pending slot returned")
        T.check(conn.pendingControl==null && conn.timer==null,"no stale task or timer")
        T.check(releases==1 && pipe.closes==1,"close only once")
        if (reason!="stop") {
            T.check(owner.admitPeer(ip,true),"next connection")
            owner.handshakes.release(ip)
            owner.rates.close(ip)
        }
    }

    T.section("body admission before 100 Continue and cleanup after short reads")
    foreach (chunked in [false,true]) foreach (perPeer in [false,true]) {
        local target=S.Server({bodyReaders=perPeer?2:1,bodyReadersPerIp=1},{},{csrf=false})
        target.post("/",function(req,res){res.text(req.body)})
        local head="POST / HTTP/1.1\r\nHost: test\r\nExpect: 100-continue\r\n"+
            (chunked?"Transfer-Encoding: chunked":"Content-Length: 1")+"\r\n\r\n"
        local body=chunked?"1\r\na\r\n0\r\n\r\n":"a"
        target.readers.acquire(ip)
        local blocked=T.Pipe([head,body])
        await target.handle(S.Stream(blocked,target.limits),null)
        T.check(blocked.output().find("HTTP/1.1 "+(perPeer?429:503))==0 && blocked.pos==1,"before read")
        if (perPeer) {
            local other=T.Pipe([head,body])
            other.ip="127.0.0.2"
            await target.handle(S.Stream(other,target.limits),null)
            T.check(other.output().find("HTTP/1.1 200")!=null,"independent upload")
        }
        T.equal(target.work_stats().bodyReaders.active,1,"original still active")
        target.readers.release(ip)
        foreach (tail in ["",body]) {
            local next=T.Pipe([head,tail])
            await target.handle(S.Stream(next,target.limits),null)
            T.check(next.output().find("HTTP/1.1 100")==0,"continue")
            T.equal(target.work_stats().bodyReaders.active,0,"reader released")
            T.equal(target.requestBytes,0,"bytes released")
        }
    }
}
T.run(suite)
