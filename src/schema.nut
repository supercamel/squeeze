// Compile trusted declarations once. Input objects are closed. For output,
// build a new tree by visiting declared fields only, before serialization.
return function(S) {
    local number=@(v) typeof v=="integer" || (typeof v=="float" && v-v==0.0)
    local bad=function() {throw "invalid JSON schema"}
    local Node
    Node=class {
        kind=null
        fields=null
        items=null
        optional=false
        permission=null
        low=null
        high=null
        constructor(spec,output,budget,depth=0,field=false) {
            if (depth>32 || --budget.nodes<0) bad()
            if (typeof spec=="string") spec={type=spec}
            if (typeof spec!="table" || !("type" in spec)) bad()
            kind=spec.type
            if (["object","array","string","integer","number","bool","null"].find(kind)==null) bad()
            local size=kind=="string" || kind=="array"
            if (size) {low=0;high=kind=="array"?4096:65536}
            foreach (k,v in spec) {
                if (k=="type") continue
                if (k=="optional" && field && typeof v=="bool") optional=v
                else if (k=="permission" && field && output && typeof v=="string" && S.token(v) && v.len()<=128)
                    permission=v
                else if (k=="fields" && kind=="object" && typeof v=="table" && v.len()<=256) {
                    fields={}
                    foreach (name,child in v) {
                        if (typeof name!="string" || !name.len() || name.len()>256 || !S.utf8(name)) bad()
                        fields[name]<-Node(child,output,budget,depth+1,true)
                    }
                } else if (k=="items" && kind=="array") items=Node(v,output,budget,depth+1)
                else if ((k=="min" || k=="max") && (size || kind=="integer" || kind=="number")) {
                    if (!number(v) || (kind!="number" && typeof v!="integer")) bad()
                    if (size && (v<0 || v>(kind=="array"?4096:65536))) bad()
                    if (k=="min") low=v
                    else high=v
                } else bad()
            }
            if ((kind=="object" && fields==null) || (kind=="array" && items==null) ||
                (low!=null && high!=null && low>high)) bad()
        }
        function visit(v,ctx) {
            if (--ctx.nodes<0) throw "schema size"
            local t=typeof v
            if (kind=="object") {
                if (t!="table") throw "schema object"
                if (!ctx.output) foreach (key,_ in v) if (!(key in fields)) throw "unknown field"
                local result={}
                foreach (name,child in fields) {
                    if (child.permission!=null && !(child.permission in ctx.grants)) continue
                    if (!(name in v)) {
                        if (child.optional) continue
                        throw "missing field"
                    }
                    ctx.bytes-=name.len()
                    result[name]<-child.visit(v[name],ctx)
                }
                return result
            }
            if (kind=="number"?!number(v):t!=kind) throw "schema type"
            local n=kind=="string" || kind=="array"?v.len():v
            if ((low!=null && n<low) || (high!=null && n>high)) throw "schema bounds"
            if (kind=="array") {
                local result=[]
                foreach (item in v) result.append(items.visit(item,ctx))
                return result
            }
            if (kind=="string") {
                ctx.bytes-=n
                if (ctx.bytes<0 || !S.utf8(v)) throw "schema string"
            }
            return v
        }
    }
    S.schema <- function(spec,output=false) {
        local root=Node(spec,output,{nodes=1024})
        return function(value,grants={}) {
            try {return root.visit(value,{output=output,grants=grants,nodes=16384,bytes=4194304})}
            catch (_) {
                if (output) throw "invalid JSON response"
                S.fail(400)
            }
        }
    }
    // Convenience for flat responses. Nested values require an explicit schema.
    S.pickFields <- function(value,spec) {
        if (typeof spec!="table" || spec.len()!=1 || !("fields" in spec) ||
            typeof spec.fields!="array" || !spec.fields.len() || spec.fields.len()>256 ||
            typeof value!="table") throw "invalid response fields"
        local result={}
        foreach (key in spec.fields) {
            if (typeof key!="string" || !(key in value) || key in result ||
                ["null","bool","string","integer","float"].find(typeof value[key])==null)
                throw "invalid response fields"
            result[key]<-value[key]
        }
        return result
    }
}
