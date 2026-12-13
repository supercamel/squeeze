// Authentication providers run synchronously on a header-only snapshot.
// Require an explicit identity and an exact match for every permission.
return function(S) {
    local permissions=function(list) {
        if (typeof list!="array" || list.len()>256) throw "invalid permissions"
        local result={}
        foreach (p in list) {
            if (typeof p!="string" || !S.token(p) || p.len()>128 || p in result)
                throw "invalid permissions"
            result[p]<-true
        }
        return result
    }
    S.Access <- class {
        declared=false
        protectedRoute=false
        required=null
        authorize=null
        constructor(options) {
            local open="public" in options
            protectedRoute="authenticated" in options
            declared=open || protectedRoute
            if ((open && (options.public!=true || protectedRoute)) ||
                (protectedRoute && options.authenticated!=true) ||
                (!protectedRoute && ("permissions" in options || "authorize" in options)))
                throw "invalid access policy"
            required=permissions("permissions" in options?options.permissions:[])
            if ("authorize" in options) {
                if (typeof options.authorize!="function") throw "invalid authorizer"
                authorize=options.authorize
            }
        }
        function validate(provider,strict) {
            if (strict && !declared) throw "missing route access policy"
            if (protectedRoute && !provider) throw "missing authentication provider"
        }
        function admit(provider,req,params) {
            if (!protectedRoute) return null
            local headers=clone req.headers, path=req.path, method=req.method, secure=req.secure
            local peer=req.peerIp, original=clone params
            local check=function() {
                local view={headers=clone headers,method=method,path=path,params=clone original,
                            secure=secure,peerIp=peer}
                local identity=provider(view)
                if (typeof identity!="table" || !("id" in identity) ||
                    typeof identity.id!="string" || !identity.id.len() || identity.id.len()>256)
                    throw "denied"
                local grants=permissions("permissions" in identity?identity.permissions:[])
                foreach (p,_ in required) if (!(p in grants)) throw "denied"
                if (authorize && authorize(view,identity)!=true) throw "denied"
                return {id=identity.id,grants=grants}
            }.bindenv(this)
            local first
            try {first=check()} catch (_) {S.fail(403)}
            req.principal<-{id=first.id,permissions=clone first.grants}
            return {grants=first.grants,recheck=function() {
                try {
                    local fresh=check()
                    if (fresh.id!=first.id) return false
                    // The original principal and response schema can still
                    // reference any permission from the admission snapshot.
                    foreach (p,_ in first.grants) if (!(p in fresh.grants)) return false
                    return true
                } catch (_) {return false}
            }}
        }
    }
}
