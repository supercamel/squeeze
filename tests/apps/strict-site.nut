return function(app,settings,files) {
    app.allow_hosts(["localhost"])
    if (!app.strict || !app.managed || app.limits.handlers!=3 ||
        app.take_secret("fixture")!="test-only") throw "bad setup"
    local consumed=false
    try {app.take_secret("fixture")} catch (_) {consumed=true}
    if (!consumed) throw "unexpected second read"
    app.get("/asset",{public=true,bodyBytes=0,downloadBytes=131072},files.asset)
    local channel=app.upstream("service")
    app.get("/",{public=true,bodyBytes=0,output={type="object",fields={ok="bool"}}},
        async function(req,res) {
            if (app.secrets!=null) throw "unclaimed secret retained"
            local data=await channel.get_input_stream().read_bytes_async(1,0)
            res.json({ok=data.get_data()=="Y",extra="omitted"})
        })
    app.get("/untyped",{public=true,bodyBytes=0},function(req,res) {
        res.json({privateValue="omitted"})
    })
}
