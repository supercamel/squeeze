// Fixed static snapshots and supervised Squirrel applications for the service.
// No request supplies a filename, import, worker argument or listening port.
return function(S,root) {
    local Gio=import("Gio"), GLib=import("GLib"), manifests=import(root+"/manifest.nut")(S)
    local types={html="text/html; charset=utf-8",css="text/css; charset=utf-8",
        js="text/javascript; charset=utf-8",txt="text/plain; charset=utf-8",json="application/json",
        jpg="image/jpeg",jpeg="image/jpeg",png="image/png",webp="image/webp",svg="image/svg+xml",
        gif="image/gif",ico="image/x-icon",woff2="font/woff2",pdf="application/pdf"}
    local snapshot=function(dir,budget,compress) {
        local files={}, scan
        scan=function(folder,prefix,depth) {
            if (depth>8 || folder.query_file_type(Gio.FileQueryInfoFlags.nofollow_symlinks,null)!=
                Gio.FileType.directory) throw "invalid static directory"
            local entries=folder.enumerate_children("standard::name,standard::type,standard::size",
                Gio.FileQueryInfoFlags.nofollow_symlinks,null)
            while (true) {
                local info=entries.next_file(null)
                if (!info) break
                if (--budget.entries<0) throw "too many static entries"
                local name=info.get_name()
                if (name[0]==46) continue
                local path=prefix+name, child=folder.get_child(name)
                if (info.get_file_type()==Gio.FileType.directory) {scan(child,path+"/",depth+1);continue}
                if (info.get_file_type()!=Gio.FileType.regular) throw "expected regular static file"
                local ext=split(name,".").top().tolower()
                if (!(ext in types) || !endswith(name.tolower(),"."+ext)) continue
                local n=info.get_size()
                if (n>S.defaults.responseBytes || n>budget.bytes) throw "static snapshot too large"
                local input=child.read(null)
                local bytes=input.read_bytes(n+1,null)
                input.close(null)
                if (bytes.get_size()!=n) throw "static file changed during preparation"
                budget.bytes-=n
                files[path]<-S.asset(n?bytes.get_data():"",types[ext],compress)
            }
            entries.close(null)
        }
        scan(Gio.File.new_for_path(dir),"/",0)
        if (!files.len()) throw "empty static site"
        return function(req,res) {
            if (req.method!="GET" && req.method!="HEAD") {
                res.header("Allow","GET, HEAD")
                S.fail(405)
            }
            local path=req.path
            if (endswith(path,"/")) path+="index.html"
            if (!(path in files)) S.fail(404)
            files[path](req,res)
        }
    }
    local inspect=function(plan,report=null) {
        local budget={bytes=33554432,entries=2048}
        foreach (site in plan.sites) {
            try {
                local route=plan.front.destinations[site.host+":"+(plan.port?plan.port:443)]
                if (site.kind=="static") route.handler=snapshot(site.origin,budget,route.site.compression)
                if (site.kind=="application") {
                    local spec=manifests.read(site.origin)
                    if (S.applicationDigest(spec.script)!=spec.sha256) throw "application integrity mismatch"
                    foreach (name,digest in spec.dependencies)
                        if (S.applicationDigest(name)!=digest) throw "application dependency integrity mismatch"
                }
            } catch (err) {
                if (!report) throw err
                report(site.host+" "+(typeof err=="string"?err:"cannot load "+site.kind+" resources"))
            }
        }
    }
    // One event loop drives the active and staged pools. The previous pool
    // remains available for admitted uploads that have yet to enter a handler.
    local groups=[]
    local tick=function() {
        for (local i=groups.len()-1;i>=0;--i) {
            local group=groups[i], live=false
            foreach (_,pool in group.pools) if (pool.tick()) live=true
            if (!live) {
                foreach (_,pool in group.pools) pool.close()
                groups.remove(i)
            }
        }
        return true
    }
    local retire=function(group) {
        if (!group) return
        foreach (_,pool in group.pools) pool.stop()
    }
    local stage=function(plan) {
        local group=null
        try {
            foreach (i,site in plan.sites) if (site.kind=="application") {
                if (!group) {
                    if (groups.len()>=4) throw "previous application pools still draining"
                    group=S.Applications()
                }
                local spec=manifests.read(site.origin)
                spec.pool<-{workers=1}
                local port=group.add("site"+i,spec)
                local route=plan.front.destinations[site.host+":"+(plan.port?plan.port:443)]
                route.site.worker<-"127.0.0.1:"+port
                route.site.origins.append(S.proxyOrigin("http://"+route.site.worker))
            }
        } catch (err) {
            if (group) group.stop()
            throw err
        }
        if (group) groups.append(group)
        return group
    }
    local wait=async function(group) {
        if (!group) return
        local until=GLib.get_monotonic_time()+8000000
        while (!group.ready()) {
            if (GLib.get_monotonic_time()>=until) {
                retire(group)
                throw "application worker readiness timed out"
            }
            await sqgi.sleep(50)
        }
    }
    local close=function() {
        foreach (group in groups) retire(group)
        if (!groups.len()) return
        local context=GLib.MainContext.default()
        while (groups.len()) context.iteration(true)
    }
    return {inspect=inspect,tick=tick,stage=stage,wait=wait,retire=retire,close=close}
}
