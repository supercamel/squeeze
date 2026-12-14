// One loopback listener, one fresh route table per successful edit.
return function(S,script,port,project,manifests,announce,automatic) {
    local GLib=import("GLib"), Gio=import("Gio")
    local dir=GLib.path_get_dirname(script), current=null
    local log=function(line) {print(line+"\n");stdout.flush()}
    local report=function(err) {
        error("Squeeze dev: "+(typeof err=="string"?err:"application error")+"\n")
    }
    local Development=class extends S.StandaloneServer {
        function exchange(conn,req,keep,plan,charge) {
            log(req.method+" "+req.path)
            return base.exchange(conn,req,keep,plan,charge)
        }
        function errorHead(status,err,tls,multiplexed) {
            if (status!=500) return base.errorHead(status,err,tls,multiplexed)
            // Never send an exception string, locals or source to a client.
            local body="Squeeze dev: application error. Check your terminal, edit the file and save to retry.\n"
            return "HTTP/1.1 500 Internal Server Error\r\nContent-Type: text/plain; charset=utf-8\r\n"+
                "Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"+
                "Content-Length: "+body.len()+"\r\n\r\n"+body
        }
    }
    local Listener=class extends S.StandaloneServer {
        function accept(raw,cert,hosts=null) {return current.accept(raw,cert,hosts)}
    }
    local listener=Listener().allow_loopback()
    local files=function() {
        local result=[script]
        foreach (name in project.read(dir,false)) result.append(manifests.dependency(script,name))
        return result
    }
    local snapshot=function() {
        local stamp=""
        // Poll metadata only. Reading every asset on each tick penalises
        // projects with large files even when no one is editing them.
        foreach (name in files()) {
            local file=Gio.File.new_for_path(name)
            local info=file.query_info("standard::size,time::modified,time::modified-usec,id::file",
                Gio.FileQueryInfoFlags.none,null)
            stamp+=name+":"+info.get_size()+":"+info.get_attribute_uint64("time::modified")+
                ":"+info.get_attribute_uint32("time::modified-usec")+":"+info.get_attribute_string("id::file")+"\n"
        }
        return stamp
    }
    local load=function() {
        // SQGI normally caches modules for the life of the VM. Scope the
        // declared Squirrel files to this edit, including their imports.
        local sources={}, cache={}, env=clone getroottable()
        foreach (path in files()) if (endswith(path,".nut"))
            sources[path]<-GLib.file_get_contents(path)
        local original=env["import"]
        env["import"]=function(name,...) {
            if (endswith(name,".nut")) {
                local path=GLib.canonicalize_filename(name,dir)
                if (path in sources) {
                    if (!(path in cache)) {
                        local code=compilestring(sources[path],path)
                        code.setroot(env)
                        cache[path]<-null
                        cache[path]=code.call(env)
                    }
                    return cache[path]
                }
            }
            return original.acall([this,name].extend(vargv))
        }
        local candidate=Development().allow_loopback()
        candidate.onError=report
        S.registerApplication(env["import"](script),candidate,{},{})
        candidate.checkListener(Gio.InetAddress.new_from_string("127.0.0.1"),false)
        return candidate
    }
    local stamp=snapshot()
    current=load()
    local bound
    try {bound=listener.listen(port)} catch (e) {
        if (!automatic || typeof e!="instance" || e.code!=Gio.IOErrorEnum.address_in_use) throw e
        bound=listener.listen(0)
    }
    announce(bound)
    log("Watching "+dir+" (Ctrl+C to stop)")
    local pending=null
    sqgi.timeout_add(300,function() {
        if (listener.stopping) return false
        local next
        try {next=snapshot()} catch (e) {
            if (pending!="missing") report("Cannot read project files. Keeping the last working version.")
            pending="missing"
            return true
        }
        if (next==stamp) {pending=null;return true}
        if (next!=pending) {pending=next;return true}
        stamp=next
        try {
            local candidate=load()
            local previous=current
            current=candidate
            previous.stop()
            log("Reloaded "+GLib.path_get_basename(script))
        } catch (e) {
            report(e)
            log("Keeping the last working version. Save again to retry.")
        }
        collectgarbage()
        return true
    })
    if (GLib.DIR_SEPARATOR_S=="/") foreach (sig in [2,15])
        GLib.unix_signal_add(0,sig,function(){listener.stop();current.stop();return false})
    listener.run()
}
