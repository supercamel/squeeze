// The supervisor only reads a digest and checks files. Application code
// runs in the worker for serve, or directly in the explicit run mode.
local GLib=import("GLib")
return function(root,vargv,portable) {
    local S=import(root+"/../squeeze.nut")
    local usage="squeeze run app.nut [--port N]\n"+
                "squeeze build app.nut [--dependency relative/path ...]\n"
    if (GLib.DIR_SEPARATOR_S=="/") usage+="squeeze package app.nut --name NAME [--target linux|windows] [--output DIR]\n"
    if (portable) {
        usage+="squeeze demo [--port N]\nsqueeze version\n"
        if (!vargv.len() || vargv[0]=="demo") {
            vargv=["run",root+"/demo.nut"].extend(vargv.len()?vargv.slice(1):[])
        } else if (["version","--help","package","run","build"].find(vargv[0])==null) throw usage
    } else usage+="squeeze serve app.squeeze [--port N] [--workers N]\n"+
                "squeeze init [--interactive|--non-interactive] [--config server.nut]\n"+
                "squeeze check|doctor|start [--config server.nut]\n"+
                "squeeze sites [--pending] [--config server.nut]\n"+
                "squeeze config --dump|--diff [--config server.nut]\nsqueeze config --live\n"+
                "squeeze version|enable|disable|restart|status|reload\n"+
                "squeeze logs [-f] [-n N]\n"
    if (vargv.len()==1 && vargv[0]=="--help") {print(usage);return}
    if (vargv.len() && ["init","check","sites","doctor","start","config","version","status","reload","enable","disable","restart","logs"].find(vargv[0])!=null) {
        // Never print a VM stack or local variables with service diagnostics.
        seterrorhandler(function(err) {
            error("Squeeze: "+(typeof err=="string"?err:"service command failed")+"\n")
        })
        import(root+"/service.nut")(S,root,vargv,usage)
        return
    }
    if (vargv.len() && vargv[0]=="package" && GLib.DIR_SEPARATOR_S=="/") {
        local Gio=import("Gio")
        local launcher=Gio.SubprocessLauncher.new(0)
        // A child packager must use its own SDK, outside this AppImage.
        foreach (key in ["SQGI_APP_SHARE","SQGI_APPDIR","APPIMAGE","APPDIR","LD_LIBRARY_PATH",
                        "GI_TYPELIB_PATH","GIO_MODULE_DIR","GIO_EXTRA_MODULES","GIO_USE_TLS"])
            launcher.unsetenv(key)
        local child=launcher.spawnv(["/usr/bin/python3","-I",root+"/package.py"].extend(vargv.slice(1)))
        launcher.close()
        child.wait(null)
        if (!child.get_successful()) throw "packaging failed"
        return
    }
    if (vargv.len()<2 || ["run","build","serve"].find(vargv[0])==null) throw usage
    local command=vargv[0], file=GLib.canonicalize_filename(vargv[1],null)
    local suffix=command=="serve"?".squeeze":".nut"
    if (!endswith(file,suffix)) throw usage
    local stem=file.slice(0,-suffix.len()), script=stem+".nut", manifest=stem+".squeeze"
    local manifests=import(root+"/manifest.nut")(S)
    local args={}, dependencies=[]
    for (local i=2;i<vargv.len();i+=2) {
        local name=vargv[i]
        if (command=="build" && name=="--dependency" && i+1<vargv.len()) {
            dependencies.append(vargv[i+1])
            continue
        }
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
        manifests.build(script,manifest,dependencies)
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
    local spec=manifests.read(manifest)
    local apps=S.Applications()
    local workers="--workers" in args?args["--workers"]:S.defaultWorkers
    // Reserve the supervisor's minimum per-worker allowance. Aggregate
    // request and connection budgets still come from Applications.
    local pool={workers=workers,memoryMiB=max(1024,512*workers)}
    spec.port<-port
    spec.pool<-pool
    local bound=apps.add("site",spec)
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
}
