// Run independent checks even when one resource is missing. Never start a
// worker, import an application, or issue certificates in a diagnostic pass.
return function(S,plan,resources,loadCertificate,log) {
    local Gio=import("Gio"), GLib=import("GLib")
    local errors=0
    local error=function(message) {++errors;log("ERROR  "+message)}
    local ok=function(message) {log("OK     "+message)}
    ok("Configuration resolved ("+plan.sites.len()+" sites)")
    if (plan.tls.http2) {
        try {import("SqMux","1.0");ok("HTTP/2 module loaded")}
        catch (_) {error("HTTP/2 module missing. Install SqMux or set http2=false.")}
    }
    if (plan.certificates.len()) {
        try {import("SqFront","1.0");ok("SNI module loaded")}
        catch (_) {error("SNI module missing. Install SqFront.")}
    }
    local live=null
    if (GLib.file_test("/run/squeeze/active.json",GLib.FileTest.is_regular)) {
        try {
            local state=sqgi.json.parse(GLib.file_get_contents("/run/squeeze/active.json"))
            local child=Gio.Subprocess.new(["/usr/bin/systemctl","show","-p","MainPID","--value",
                "squeeze.service"],Gio.SubprocessFlags.stdout_pipe)
            local pid=strip(child.communicate_utf8(null,null)[0])
            if (child.get_successful() && pid==state.pid.tostring()) live=state.config
        } catch (_) {log("WARN   Cannot read live state. Run as the squeeze account.")}
    }
    foreach (port in [plan.port,plan.redirect]) {
        if (!port) continue
        local label=plan.bind+":"+port
        if (live && live.bind==plan.bind && (port==live.port || port==live.redirect)) {
            ok(label+" already served by Squeeze")
            continue
        }
        local addr=Gio.InetAddress.new_from_string(plan.bind), sock
        try {
            sock=Gio.Socket.new(addr.get_family(),Gio.SocketType.stream,Gio.SocketProtocol.tcp)
            sock.bind(Gio.InetSocketAddress.new(addr,port),true)
            ok(label+" available")
        } catch (err) {
            if (err instanceof sqgi.GError && err.code==Gio.IOErrorEnum.permission_denied && port<1024)
                log("WARN   "+label+" requires the system service bind capability. Check with sudo squeeze doctor.")
            else error(label+" unavailable. Check for a port conflict or an unassigned address.")
        }
        if (sock) sock.close()
    }
    local shared=null, checked=false
    foreach (site in plan.sites) {
        local tls=clone plan.tls, name=site.host, cert
        if (name in plan.certificates) {
            foreach (k,v in plan.certificates[name]) tls[k]=v
            cert=loadCertificate(plan.front,tls,error)
        } else {
            if (!checked) {checked=true;shared=loadCertificate(plan.front,tls,error)}
            cert=shared
        }
        if (cert) {
            local identity=Gio.NetworkAddress.new(name,plan.port)
            if (cert.pem.verify(identity,cert.pem) & Gio.TlsCertificateFlags.bad_identity)
                error("TLS certificate does not cover "+name)
            else ok(name+" certificate expires "+cert.pem.get_not_valid_after().format_iso8601())
        } else if (name in plan.acme) log("       "+name+" uses ACME. Check the squeeze-acme service journal.")
        if (site.kind!="proxy") continue
        foreach (url in typeof site.origin=="array"?site.origin:[site.origin]) {
            local client=Gio.SocketClient.new()
            client.set_enable_proxy(false)
            client.set_timeout(2)
            local label=name+" -> "+url
            try {
                local addr=S.proxyOrigin(url).address
                local host=addr.get_address().to_string()
                client.connect_to_host(host=="::1"?"[::1]":host,addr.get_port(),null).close(null)
                ok(label+" reachable")
            } catch (_) {error(label+" unreachable. Check the backend listener.")}
        }
    }
    resources.inspect(plan,error)
    if (errors) throw errors+" diagnostic check(s) failed"
    ok("All checks passed")
}
