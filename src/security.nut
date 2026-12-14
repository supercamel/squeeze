// Browser-facing policy. Validate and snapshot configuration at registration.
// Request checks run before application callbacks. Response policy is applied
// after handlers, so a hook or early application response cannot skip it.
return function(S) {
    local GLib=import("GLib")
    local options=function(input,allowed) {
        if (typeof input!="table") throw "expected security options"
        foreach (k,_ in input) if (allowed.find(k)==null) throw "unknown security option: "+k
    }
    local flag=function(t,k,fallback) {
        if (!(k in t)) return fallback
        if (typeof t[k]!="bool") throw "expected boolean: "+k
        return t[k]
    }
    local seconds=function(n) {
        if (typeof n!="integer" || n<0 || n>2147483647) throw "invalid lifetime"
        return n
    }
    local printable=function(value) {
        if (typeof value!="string") return false
        foreach (c in value) if (c<32 || c>126) return false
        return true
    }
    // Cookies are host-only. Accept unquoted cookie-octets and a restricted
    // absolute path. Applications encode arbitrary values before calling.
    S.cookieHeader <- function(name,value,opts,secureTransport,remove) {
        options(opts,["path","maxAge","secure","httpOnly","sameSite"])
        if (!S.token(name) || typeof value!="string") throw "invalid cookie"
        foreach (c in value)
            if (c<33 || c>126 || c==34 || c==44 || c==59 || c==92) throw "invalid cookie value"
        local path="path" in opts?opts.path:"/"
        if (!printable(path) || !path.len() || path[0]!=47 || path.find(";")!=null ||
            path.find(",")!=null || path.find(" ")!=null) throw "invalid cookie path"
        local secure=flag(opts,"secure",true), httpOnly=flag(opts,"httpOnly",true)
        local site="sameSite" in opts?opts.sameSite:"Lax"
        if (["Strict","Lax","None"].find(site)==null) throw "invalid SameSite"
        local lower=name.tolower(), host=lower.find("__host-")==0
        local http=lower.find("__http-")==0 || lower.find("__host-http-")==0
        if (secure && !secureTransport) throw "secure cookie requires HTTPS"
        if (!secure && (host || http || lower.find("__secure-")==0 || site=="None"))
            throw "cookie requires Secure"
        if (http && !httpOnly) throw "cookie requires HttpOnly"
        if (host && path!="/") throw "host cookie requires root path"
        local out=name+"="+value+"; Path="+path
        if ("maxAge" in opts) seconds(opts.maxAge)
        if (remove) out+="; Max-Age=0"
        else if ("maxAge" in opts) out+="; Max-Age="+opts.maxAge
        if (secure) out+="; Secure"
        if (httpOnly) out+="; HttpOnly"
        out+="; SameSite="+site
        if (out.len()>4096) throw "cookie too large"
        return out
    }

    local originKey=function(value) {
        if (!printable(value)) return null
        local lower=value.tolower()
        local tls=lower.find("https://")==0
        if (!tls && lower.find("http://")!=0) return null
        local host=lower.slice(tls?8:7)
        try {S.authority(host)} catch (_) {return null}
        local port=tls?":443":":80"
        if (host.len()>port.len() && host.slice(-port.len())==port)
            host=host.slice(0,host.len()-port.len())
        return (tls?"https://":"http://")+host
    }
    local targetOrigin=function(req) {
        if (!("host" in req.headers)) return null
        return originKey((req.secure?"https://":"http://")+req.headers.host)
    }
    S.sameOrigin <- function(req,value) {
        local source=originKey(value)
        return source!=null && source==targetOrigin(req)
    }
    local origins=function(list) {
        if (typeof list!="array" || !list.len()) throw "expected nonempty origin list"
        local result={}
        foreach (value in list) {
            local key=originKey(value)
            if (!key) throw "invalid origin"
            result[key]<-true
        }
        return result
    }
    local tokens=function(values,lower) {
        if (typeof values!="array") throw "expected token list"
        local result=[]
        foreach (item in values) {
            if (!S.token(item) || item=="*") throw "invalid policy token"
            local key=lower?item.tolower():item
            if (result.find(key)==null) result.append(key)
        }
        return result
    }
    local corsPolicy=function(t) {
        options(t,["origins","methods","headers","credentials","maxAge","exposeHeaders"])
        if (!("origins" in t)) throw "missing CORS origins"
        local methods=tokens("methods" in t?t.methods:["GET","HEAD"],false)
        if (!methods.len()) throw "missing CORS methods"
        return {
            origins=origins(t.origins), methods=methods,
            headers=tokens("headers" in t?t.headers:[],true),
            expose=tokens("exposeHeaders" in t?t.exposeHeaders:[],true),
            credentials=flag(t,"credentials",false),
            maxAge=seconds("maxAge" in t?t.maxAge:600)
        }
    }
    local vary=function(res,fields) {
        local pair=null, values=[]
        foreach (header in res.headers) if (header[0].tolower()=="vary") {
            if (pair) throw "duplicate Vary"
            pair=header
            values=S.list(header[1])
        }
        local seen={}
        foreach (value in values) seen[value.tolower()]<-true
        if ("*" in seen) return
        foreach (value in fields) if (!(value.tolower() in seen)) values.append(value)
        local result=GLib.strjoinv(", ",values)
        if (pair) pair[1]=result
        else res.header("Vary",result)
    }
    local referrers=["no-referrer","no-referrer-when-downgrade","origin","origin-when-cross-origin",
        "same-origin","strict-origin","strict-origin-when-cross-origin","unsafe-url"]
    local privateFields={
        cookie=true, authorization=true, ["proxy-authorization"]=true,
        ["www-authenticate"]=true, ["proxy-authenticate"]=true,
        ["authentication-info"]=true, ["proxy-authentication-info"]=true
    }
    S.Security <- class {
        common=null
        hsts=null
        csrf=true
        trusted=null
        cors=null
        rawCookies=false
        allowPublicHttp=false
        constructor(t) {
            options(t,["framing","csp","nosniff","referrerPolicy","hsts","csrf","csrfOrigins","cors",
                       "resourcePolicy","openerPolicy","allowRawCookies","allowPublicHttp"])
            common=[]
            local framing="framing" in t?t.framing:"deny"
            local csp="csp" in t?t.csp:
                "default-src 'self'; base-uri 'none'; object-src 'none'; form-action 'self'"
            if (csp==false) csp=""
            else if (!printable(csp) || !S.trim(csp).len() || csp.find(",")!=null) throw "invalid CSP"
            csp=S.trim(csp)
            if (framing!=false) {
                if (framing!="deny" && framing!="sameorigin") throw "invalid framing policy"
                if (csp.tolower().find("frame-ancestors")!=null) throw "conflicting frame policy"
                if (csp.len()) csp+=csp.slice(-1)==";"?" ":"; "
                csp+="frame-ancestors "+(framing=="deny"?"'none'":"'self'")
                common.append(["X-Frame-Options",framing=="deny"?"DENY":"SAMEORIGIN"])
            }
            if (csp.len()) common.append(["Content-Security-Policy",csp])
            if (flag(t,"nosniff",true)) common.append(["X-Content-Type-Options","nosniff"])
            local ref="referrerPolicy" in t?t.referrerPolicy:"no-referrer"
            if (ref!=false) {
                if (referrers.find(ref)==null) throw "invalid referrer policy"
                common.append(["Referrer-Policy",ref])
            }
            local resource="resourcePolicy" in t?t.resourcePolicy:"same-origin"
            if (resource!=false) {
                if (["same-origin","same-site","cross-origin"].find(resource)==null)
                    throw "invalid resource policy"
                common.append(["Cross-Origin-Resource-Policy",resource])
            }
            local opener="openerPolicy" in t?t.openerPolicy:"same-origin"
            if (opener!=false) {
                if (["same-origin","same-origin-allow-popups","unsafe-none"].find(opener)==null)
                    throw "invalid opener policy"
                common.append(["Cross-Origin-Opener-Policy",opener])
            }
            allowPublicHttp=flag(t,"allowPublicHttp",false)
            rawCookies=flag(t,"allowRawCookies",false)
            if ("hsts" in t && t.hsts!=false)
                hsts="max-age="+(t.hsts==true?31536000:seconds(t.hsts))
            csrf=flag(t,"csrf",true)
            if ("csrfOrigins" in t) {
                if (!csrf) throw "csrfOrigins requires csrf"
                trusted=origins(t.csrfOrigins)
            }
            if ("cors" in t) cors=corsPolicy(t.cors)
        }
        function inspect(req) {
            local h=req.headers
            // Snapshot cache eligibility before application code can change
            // request headers. Cache storage always requires a positive choice.
            local cacheable=(req.method=="GET" || req.method=="HEAD") &&
                !("cookie" in h) && !("authorization" in h) && !("proxy-authorization" in h)
            local plan={policy=this,secure=req.secure,origin=null,preflight=false,
                        method=null,headers=[],cacheable=cacheable}
            // Upgrades have a separate route-specific WebSocket origin policy.
            if (req.upgrade) {
                if (req.method!="GET" || h.upgrade.tolower()!="websocket") S.fail()
                return plan
            }
            local unsafe=["GET","HEAD","OPTIONS"].find(req.method)==null
            local preflight=cors && req.method=="OPTIONS" && "access-control-request-method" in h
            if (!cors && !(csrf && unsafe)) return plan
            local source="origin" in h?originKey(h.origin):null
            local target=targetOrigin(req)
            if (csrf && unsafe && (!source || (trusted?!(source in trusted):source!=target))) S.fail(403)
            if (!cors || (!preflight && !("origin" in h))) return plan
            if (!source) S.fail(403)
            if (!preflight && source==target) return plan
            local method=preflight?h["access-control-request-method"]:req.method
            if (!(source in cors.origins) || cors.methods.find(method)==null) S.fail(403)
            plan.origin=h.origin
            if (preflight) {
                if (req.chunked || req.length || "expect" in h) S.fail()
                plan.preflight=true
                plan.method=method
                if ("access-control-request-headers" in h)
                    foreach (name in S.list(h["access-control-request-headers"])) {
                        local key=name.tolower()
                        if (cors.headers.find(key)==null) S.fail(403)
                        if (plan.headers.find(key)==null) plan.headers.append(key)
                    }
            }
            return plan
        }
        function apply(res,plan,keepExisting=false) {
            local cache=null, present=keepExisting?{}:null
            local eligible=("cacheable" in plan) && plan.cacheable &&
                (res.code==200 || res.code==203 || res.code==204 || res.code==206 || res.code==304) &&
                !(plan.origin && cors && cors.credentials)
            foreach (field in res.headers) {
                local name=field[0].tolower()
                if (present) present[name]<-true
                if (name=="cache-control") {
                    if (cache!=null) throw "duplicate Cache-Control"
                    cache=field
                }
                if (name=="set-cookie") {
                    if (!rawCookies && (res.issuedCookies==null || !(field in res.issuedCookies) ||
                        res.issuedCookies[field]!=field[1])) throw "use cookie or clear_cookie"
                    eligible=false
                }
                if (eligible && name in privateFields) eligible=false
                if (cors && name.find("access-control-")==0) throw "CORS headers managed by security policy"
            }
            local varyCredentials=false
            if (cache==null) res.header("Cache-Control","no-store")
            else if (!eligible) cache[1]="no-store"
            else {
                local value=typeof cache[1]=="string"?S.trim(cache[1]):""
                if (!value.len()) throw "empty Cache-Control"
                // A cache can serve an anonymous response for a signed-in request.
                varyCredentials=value.tolower()!="no-store"
            }
            if (cors || varyCredentials) {
                local fields=cors?["Origin"]:[]
                if (varyCredentials) fields.extend(["Cookie","Authorization"])
                if (plan.preflight)
                    fields.extend(["Access-Control-Request-Method","Access-Control-Request-Headers"])
                vary(res,fields)
            }
            foreach (pair in common)
                if (!present || !(pair[0].tolower() in present)) res.header(pair[0],pair[1])
            if (hsts && plan.secure && (!present || !("strict-transport-security" in present)))
                res.header("Strict-Transport-Security",hsts)
            if (!plan.origin) return
            res.header("Access-Control-Allow-Origin",plan.origin)
            if (cors.credentials) res.header("Access-Control-Allow-Credentials","true")
            if (plan.preflight) {
                res.header("Access-Control-Allow-Methods",plan.method)
                if (plan.headers.len()) res.header("Access-Control-Allow-Headers",GLib.strjoinv(", ",plan.headers))
                res.header("Access-Control-Max-Age",cors.maxAge.tostring())
            } else if (cors.expose.len())
                res.header("Access-Control-Expose-Headers",GLib.strjoinv(", ",cors.expose))
        }
    }
}
