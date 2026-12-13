// Concurrency is independent of arrival rates and retained byte counts.
// Reserve and release on the owning GLib loop, without yielding in between.
return function(S) {
    local Gio=import("Gio")
    S.Slots <- class {
        maximum=0
        perPeer=0
        used=0
        peers=null
        busy=0
        limited=0
        constructor(total,perIp) {
            maximum=total
            perPeer=perIp
            peers={}
        }
        function acquire(ip) {
            if (used>=maximum) {++busy;return 503}
            local count=ip in peers?peers[ip]:0
            if (count>=perPeer) {++limited;return 429}
            peers[ip]<-count+1
            ++used
            return 0
        }
        function release(ip) {
            if (!(ip in peers)) throw "unowned capacity"
            if (--peers[ip]==0) delete peers[ip]
            --used
        }
        function stats() {
            return {active=used,peers=peers.len(),serverRejected=busy,peerRejected=limited}
        }
    }
    // Positive allowlist. Unknown, DTLS and future protocol values do not
    // imply that the requested TCP transport policy was negotiated.
    S.acceptsTLS <- function(version,minimum) {
        if (minimum!="1.2" && minimum!="1.3") throw "invalid minimum TLS version"
        return version==Gio.TlsProtocolVersion.tls_1_3 ||
               (minimum=="1.2" && version==Gio.TlsProtocolVersion.tls_1_2)
    }
}
