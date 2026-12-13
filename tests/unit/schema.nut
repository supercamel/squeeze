local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/checks.nut"), S=T.S
T.section("schema compilation and depth")
foreach (s in [0,{},null,[],{type="other"},{type="number",min="1"},{type="array"},{type="object"},
    {type="object",fields={x={type="bool",permission="read"}}},{type="string",optional=false},
    {type="integer",min=0.1},{type="bool",max=3},{type="string",min=-1},{type="string",max=65537},
    {type="array",items="integer",max=4097},{type="array",items="number",min=4,max=3},
    {type="object",fields={[""]="bool"}},{type="integer",unsupported=true}])
    T.rejects(@() S.schema(s),"invalid JSON schema","invalid declaration")
local cycle={type="array"}
cycle.items<-cycle
T.rejects(@() S.schema(cycle),"invalid JSON schema","recursive declaration")
T.section("scalar type and exact limits")
foreach (kind,valid in {bool=[true,false],integer=[0,1,-1],number=[0,1,-1,2.5],string=["a",""],["null"]=[null]}) {
    local read=S.schema(kind), write=S.schema(kind,true)
    foreach (v in [true,false,0,1,-1,2.5,"a","",null,{},[]]) {
        if (valid.find(v)!=null) {
            T.equal(read(v),v,"accepted scalar")
            T.equal(write(v),v,"projected scalar")
        } else {
            T.rejects(@() read(v),400,"bad scalar")
            T.rejects(@() write(v),"invalid JSON response","bad output")
        }
    }
}
foreach (n in [0,1,2,16,127,255,256,4096]) {
    local exact=S.schema({type="string",min=n,max=n})
    T.equal(exact(T.repeat("a",n)).len(),n,"exact length")
    if (n) T.rejects(@() exact(T.repeat("a",n-1)),400,"short")
    T.rejects(@() exact(T.repeat("a",n+1)),400,"long")
}
T.section("nested allowlist, typed arrays and field permissions")
local spec={type="object",fields={
    rows={type="array",max=2,items={type="object",fields={id="integer",
        name={type="string",optional=true},internal={type="bool",permission="read.private"}}}}
}}
local project=S.schema(spec,true)
local raw={rows=[{id=1,internal=false,secret="x"},{id=2,name="two",internal=true}],other=true}
local projected=project(raw)
T.check(projected.len()==1 && projected.rows.len()==2 && projected.rows[0].len()==1 &&
    projected.rows[1].name=="two" && !("internal" in projected.rows[1]),"nested projection")
T.check(project(raw,{["read.private"]=true}).rows[1].internal,"authorized field")
T.check(raw.rows[0].secret=="x" && raw.other,"original intact")
raw.rows.append({id=3})
T.rejects(@() project(raw),"invalid JSON response","array maximum")
local read=S.schema({type="array",items={type="object",fields={id="integer"}},min=1,max=2})
foreach (v in [[],[1],[{}],[{id="1"}],[{id=1,x=2}],[{id=1},{id=2},{id=3}]])
    T.rejects(@() read(v),400,"closed input")
T.equal(read([{id=1},{id=2}])[1].id,2,"nested array")
T.section("response contract and production cookies")
local flat=S.Response().json({a=1,b=2},{fields=["a"]})
T.equal(flat.body,"{\"a\":1}","flat allowlist")
foreach (opts in [{},null,{fields=[]},{fields=["a","a"]},{fields=["missing"]},{fields=["nested"]}]) {
    if (opts==null) continue
    T.rejects(@() S.Response().json({a=1,nested={} },opts),"invalid response fields","invalid selection")
}
local strict=S.Response(true)
strict.strict=true
T.rejects(@() strict.json({}),"missing JSON response schema","explicit output schema")
foreach (o in [{secure=false},{httpOnly=false},{sameSite="None"}])
    T.rejects(@() strict.cookie("test","value",o),"unsafe production cookie","cookie restrictions")
strict.cookie("test","value")
strict.text("ok").checkPolicy()
local response=S.Response()
response.project=project
raw.rows.pop()
response.json(raw)
response.checkPolicy()
T.check(response.body.find("secret")==null && response.body.find("other")==null,"wire allowlist")
response.body="changed"
T.rejects(@() response.checkPolicy(),"expected projected JSON response","overwritten body")
response.producer=@() null
T.rejects(@() response.checkPolicy(),"unexpected response stream","no unvalidated streams")
T.finish()
