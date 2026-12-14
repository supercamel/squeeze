// HTTP-01 must also work for a newly staged name before its TLS site is
// active. Only root-provisioned public tokens can bypass the redirect list.
return function(S) {
    local prefix="/.well-known/acme-challenge/"
    local token=function(req) {
        if (!startswith(req.path,prefix) || req.path.len()>prefix.len()+128) return null
        local name=req.path.slice(prefix.len())
        if (!name.len()) return null
        foreach (c in name)
            if (!(c>=65 && c<=90 || c>=97 && c<=122 || c>=48 && c<=57 || c==45 || c==95))
                return null
        return name
    }
    local Listener=class extends S.DevelopmentServer {
        function checkHost(req,listenerHosts=null) {
            if (token(req) && "host" in req.headers) return
            base.checkHost(req,listenerHosts)
        }
    }
    local serve=function(req,res) {
        local name=token(req)
        if (!name) return false
        local proof
        try {proof=S.readSecret("/run/squeeze-http01"+prefix+name)}
        catch (_) {S.fail(404)}
        res.bytes(proof,"application/octet-stream")
        return true
    }
    return {Listener=Listener,serve=serve}
}
