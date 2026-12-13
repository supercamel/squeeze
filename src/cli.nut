// The supervisor only reads a digest and checks files. Application code
// runs in the worker for serve, or directly in the explicit run mode.
local GLib=import("GLib")
local root=GLib.path_get_dirname(GLib.canonicalize_filename(__FILE__,null))
local S=import(root+"/../squeeze.nut")
local usage="squeeze run app.nut [--port N]\n"+
            "squeeze build app.nut\n"+
            "squeeze serve app.squeeze [--port N] [--workers N]\n"
if (vargv.len()==1 && vargv[0]=="--help") {print(usage);return}
if (vargv.len()<2 || ["run","build","serve"].find(vargv[0])==null) throw usage
local command=vargv[0], file=GLib.canonicalize_filename(vargv[1],null)
local suffix=command=="serve"?".squeeze":".nut"
if (!endswith(file,suffix)) throw usage
local stem=file.slice(0,-suffix.len()), script=stem+".nut", manifest=stem+".squeeze"
local args={}
for (local i=2;i<vargv.len();i+=2) {
    local name=vargv[i]
    if (command=="build" || i+1>=vargv.len() || name in args ||
        (name!="--port" && !(command=="serve" && name=="--workers"))) throw usage
    local value=vargv[i+1], n=0
    if (!value.len()) throw usage
    foreach (c in value) {
        if (c<48 || c>57 || (n=n*10+c-48)>65535) throw usage
    }
    if (name=="--workers" && (n<1 || n>64)) throw usage
    args[name]<-n
}
local port="--port" in args?args["--port"]:8080
local announce=function(bound) {
    print("Listening on http://127.0.0.1:"+bound+"\n")
    stdout.flush()
}
if (command=="build") {
    local data=sqgi.json.stringify({version=1,sha256=S.applicationDigest(script)})
    if (!GLib.file_set_contents(manifest,data+"\n")) throw "cannot write application manifest"
    print("Built "+manifest+"\n")
    return
}
if (command=="run") {
    local app=S.loopback()
    S.registerApplication(import(script),app,{},{})
    local bound=app.listen(port)
    if (GLib.DIR_SEPARATOR_S=="/") foreach (sig in [2,15])
        GLib.unix_signal_add(0,sig,function(){app.stop();return true})
    announce(bound)
    app.run()
    return
}
// Never accept a path or executable options from the manifest. Resolve the
// matching sibling module, then let Applications verify its pin in both VMs.
local pin
try {pin=S.parseJson(S.readSecret(manifest))}
catch (_) {throw "cannot read application manifest"}
if (typeof pin!="table" || pin.len()!=2 || !("version" in pin) ||
    typeof pin.version!="integer" || pin.version!=1 || !("sha256" in pin))
    throw "invalid application manifest"
local apps=S.Applications()
local workers="--workers" in args?args["--workers"]:S.defaultWorkers
// Reserve the supervisor's minimum per-worker allowance. Aggregate
// request and connection budgets still come from Applications.
local pool={workers=workers,memoryMiB=max(1024,512*workers)}
local bound=apps.add("site",{script=script,sha256=pin.sha256,port=port,pool=pool})
local announced=false, failed=false
sqgi.timeout_add(100,function() {
    local state=apps.status("site")
    if (state.quarantined) {
        failed=true
        apps.stop()
        return false
    }
    if (!announced && state.ready) {announce(bound);announced=true}
    return !apps.stopping
})
apps.run()
if (failed) throw "application worker quarantined after repeated failures"
