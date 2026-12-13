local GLib=import("GLib")
local S=import(GLib.path_get_dirname(__FILE__)+"/../squeeze.nut")
if (S.isWorker()) {
    local app=S.DevelopmentServer()
    app.get("/",function(req,res) {res.text("ok")})
    app.get("/slow",async function(req,res) {await sqgi.sleep(400);res.text("finished")})
    if (GLib.getenv("SQUEEZE_WORKER_TEST_CERT") || GLib.getenv("SQUEEZE_TEST_PARENT_ONLY"))
        throw "unexpected inherited environment"
    if (GLib.getenv("SQUEEZE_LINUX_SANDBOX") && GLib.getenv("SQGI_JIT")!="0")
        throw "restricted workers require interpreter mode"
    local approved=GLib.getenv("APP_TEST_APPROVED")
    if (approved) {
        local source=app.open_file(approved,131072)
        app.get("/page",async function(req,res) {
            local content=await source.read()
            res.bytes(content)
        })
    }
    local asset=GLib.getenv("APP_TEST_ASSET")
    if (asset) {
        local Gio=import("Gio"), file=Gio.File.new_for_path(asset)
        app.get("/asset",async function(req,res) {
            local input
            try {input=await file.read_async(0)}
            catch (err) {
                if (!(err instanceof sqgi.GError) || err.code!=Gio.IOErrorEnum.permission_denied) throw err
                res.status(403).text("denied")
                return
            }
            local chunk=await input.read_bytes_async(256,0)
            await input.close_async(0)
            res.text(chunk.get_data())
        })
    }
    local cert=GLib.getenv("APP_TEST_CERT")
    S.worker(app,cert?{certificate=cert,private_key=cert+".key"}:null)
} else {
    local limits={workers=2,memoryMiB=1024,cpuSeconds=90,
        watchdogMs=1200,graceMs=2000,recycleMs=vargv[0].tointeger(),backoffMs=250}
    if (vargv.len()>1) limits.openFiles<-vargv[1].tointeger()
    if (vargv.len()>2) limits.memoryMiB=vargv[2].tointeger()
    local cert=GLib.getenv("SQUEEZE_WORKER_TEST_CERT")
    limits.workerEnv<-{}
    if (cert) limits.workerEnv.APP_TEST_CERT<-cert
    local asset=GLib.getenv("SQUEEZE_TEST_ASSET")
    if (asset) limits.workerEnv.APP_TEST_ASSET<-asset
    local approved=GLib.getenv("SQUEEZE_TEST_APPROVED")
    if (approved) limits.workerEnv.APP_TEST_APPROVED<-approved
    local policy=GLib.getenv("SQUEEZE_TEST_SANDBOX")
    if (policy) limits.linuxSandbox<-policy
    local pool=S.Supervisor(__FILE__,limits)
    local port=pool.listen(0)
    // Report only workers that have sent their first heartbeat. No need
    // for the test harness to guess when the child has finished exec.
    local last=null
    sqgi.timeout_add(25,function() {
        if (pool.stopping) return false
        if (!pool.ready()) return true
        local ids=[]
        foreach (slot in pool.slots) {
            local id=slot.child.get_identifier()
            if (!id) return true
            ids.append(id)
        }
        local line=port+" "+GLib.strjoinv(" ",ids)
        if (line!=last) {print(line+"\n");stdout.flush();last=line}
        return true
    })
    pool.run()
}
