// Groups expand into ordinary registrations. No prefix lookup or policy
// merging is needed during request dispatch.
return function(S) {
    local combine=function(parent,child) {
        if (typeof child!="table") throw "invalid route options"
        local out=clone parent
        if ("authenticated" in child && "public" in out) delete out.public
        foreach (key,value in child) {
            if (key in parent) {
                if (key=="requireTLS" && parent.requireTLS && value!=true)
                    throw "cannot relax group TLS"
                if ((key=="handlerMs" || key=="bodyBytes") &&
                    (typeof value!="integer" || value>parent[key])) throw "cannot raise group limit"
                if (key=="authorize") throw "cannot replace group authorizer"
                if (key=="permissions") {
                    // Check the child list before merging overlapping grants.
                    S.Access({authenticated=true,permissions=value})
                    local all=clone parent.permissions
                    foreach (permission in value) if (all.find(permission)==null) all.append(permission)
                    value=all
                }
            }
            out[key]<-value
        }
        return out
    }
    S.RouteGroup <- class {
        app=null
        prefix=null
        policy=null
        constructor(owner,path,options) {
            if (typeof path!="string" || !path.len() || path[0]!=47 || path.slice(-1)=="/" ||
                path.find("//")!=null || path.find("?")!=null || path.find("#")!=null)
                throw "expected group prefix like /api"
            if (typeof options!="table") throw "invalid group options"
            foreach (key,_ in options)
                if (["public","authenticated","permissions","authorize","requireTLS",
                     "bodyBytes","handlerMs"].find(key)==null) throw "invalid group option"
            S.RoutePolicy(options,owner.limits)
            app=owner
            prefix=path
            policy=clone options
            if ("permissions" in policy) policy.permissions=clone policy.permissions
        }
        function fullPath(path) {
            if (typeof path!="string" || (path.len() && path[0]!=47))
                throw "expected group path starting with /"
            return prefix+path
        }
        function group(path,options={}) {
            return app.group(fullPath(path),combine(policy,options))
        }
        function route(method,path,options,handler=null) {
            if (handler==null) {handler=options;options={}}
            local merged=combine(policy,options)
            // A group cap is an upper bound, not a request to enable GET bodies.
            if (app.strict && (method=="GET" || method=="HEAD") && "bodyBytes" in merged &&
                !("bodyBytes" in options) && !("input" in options) && !("json" in options))
                merged.bodyBytes=0
            app.route(method,fullPath(path),merged,handler)
            return this
        }
        function get(path,options,handler=null) {return route("GET",path,options,handler)}
        function post(path,options,handler=null) {return route("POST",path,options,handler)}
        function websocket(path,options,handler=null) {
            if (handler==null) {handler=options;options={}}
            app.websocket(fullPath(path),combine(policy,options),handler)
            return this
        }
    }
}
