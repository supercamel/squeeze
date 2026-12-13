return function(S) {
    local media=function(name) {
        local slash=name.find("/")
        return slash!=null && slash>0 && slash+1<name.len() && name.find("*")==null &&
            S.token(name.slice(0,slash)) && S.token(name.slice(slash+1))
    }
    // Shorthand is confined to route declarations. Nested schemas and
    // objects with a field named "type" use the explicit schema grammar.
    local routeSchema=function(spec,output) {
        if (typeof spec=="table" && spec.len() && !("type" in spec))
            spec={type="object",fields=spec}
        return S.schema(spec,output)
    }
    S.RoutePolicy <- class {
        contentTypes=null
        requireTLS=false
        bodyBytes=null
        handlerMs=null
        json=null
        access=null
        input=null
        output=null
        downloadBytes=null
        validate=null
        constructor(opts,limits) {
            if (typeof opts!="table") throw "invalid route options"
            access=S.Access(opts)
            bodyBytes=limits.bodyBytes
            handlerMs=limits.handlerMs
            foreach (k,v in opts) {
                if (["public","authenticated","permissions","authorize"].find(k)!=null) continue
                if (k=="contentTypes") {
                    if (typeof v!="array" || !v.len()) throw "invalid content types"
                    contentTypes={}
                    foreach (name in v) {
                        if (typeof name!="string" || !media(name)) throw "invalid content types"
                        contentTypes[name.tolower()]<-true
                    }
                } else if (k=="requireTLS" && typeof v=="bool") requireTLS=v
                else if (k=="bodyBytes" && typeof v=="integer" && v>=0 && v<=limits.bodyBytes) bodyBytes=v
                else if (k=="handlerMs" && typeof v=="integer" && v>0 && v<=limits.handlerMs) handlerMs=v
                else if (k=="json") json=S.jsonLimits(v)
                else if (k=="input") input=routeSchema(v,false)
                else if (k=="output") output=routeSchema(v,true)
                else if (k=="downloadBytes" && typeof v=="integer" && v>0 && v<=1073741824)
                    downloadBytes=v
                else if (k=="validate" && typeof v=="function") validate=v
                else throw "invalid route option"
            }
            if (downloadBytes && output) throw "conflicting response contracts"
            if (validate && !input) throw "validation requires an input schema"
            if (input && !json) json=S.jsonLimits({})
            if (json && !contentTypes) contentTypes={["application/json"]=true}
        }
        function check(provider,strict) {
            access.validate(provider,strict)
            if (strict && !bodyBytes && json) throw "production JSON input requires a body"
            if (strict && bodyBytes && !input) throw "production routes require input schema or bodyBytes=0"
        }
        function inspect(req) {
            if (requireTLS && !req.secure) S.fail(403)
            if (req.length>bodyBytes || (bodyBytes==0 && req.chunked)) S.fail(413)
            if (!contentTypes) return
            if (!("content-type" in req.headers) || "content-encoding" in req.headers) S.fail(415)
            local name=req.headers["content-type"].tolower(), sep=name.find(";")
            if (sep!=null) {
                local attr=S.trim(name.slice(sep+1))
                if (attr!="charset=utf-8" && attr!="charset=\"utf-8\"") S.fail(415)
                name=S.trim(name.slice(0,sep))
            }
            if (!(name in contentTypes)) S.fail(415)
        }
        function decode(req) {
            if (!json) return
            local parsed=S.parseJson(req.body,json)
            if (input) parsed=input(parsed)
            if (validate && validate(parsed)!=true) S.fail(400)
            req.json=@() parsed
        }
    }
}
