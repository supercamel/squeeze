// A sidecar can name only relative dependencies of its sibling application.
return function(S) {
    local GLib=import("GLib"), Gio=import("Gio")
    local dependency=function(script,name) {
        if (typeof name!="string" || !name.len() || name.len()>512 ||
            name.find("\\")!=null || name.find(":")!=null ||
            name.find("/")==0 || name.find("//")!=null || endswith(name,"/"))
            throw "invalid manifest dependency"
        foreach (c in name) if (c<32) throw "invalid manifest dependency"
        foreach (part in split(name,"/"))
            if (part=="." || part=="..") throw "invalid manifest dependency"
        local path=GLib.canonicalize_filename(name,GLib.path_get_dirname(script))
        if (path==script || path==script.slice(0,-4)+".squeeze") throw "invalid manifest dependency"
        return path
    }
    local analyse=function(path) {
        local checker=GLib.find_program_in_path("sqgicheck")
        if (!checker) {
            // Older standalone and Windows distributions lack the checker.
            print("sqgicheck unavailable, checking syntax only\n")
            compilestring(GLib.file_get_contents(path),path)
            return
        }
        // Squeeze installs its exports dynamically. Analyse each declared
        // source independently to avoid treating those exports as missing.
        local launcher=Gio.SubprocessLauncher.new(0)
        local child=launcher.spawnv([checker,"--no-recursive","--",path])
        launcher.close()
        child.wait(null)
        if (!child.get_successful()) throw "sqgicheck failed"
    }
    local build=function(script,manifest,names) {
        local pin={version=1,sha256=S.applicationDigest(script)}
        if (names.len()) {
            pin.version=2
            pin.dependencies<-{}
            if (names.len()>32) throw "too many manifest dependencies"
            foreach (name in names) {
                if (name in pin.dependencies) throw "duplicate manifest dependency"
                pin.dependencies[name]<-S.applicationDigest(dependency(script,name))
            }
        }
        analyse(script)
        foreach (name in names) if (endswith(name,".nut")) analyse(dependency(script,name))
        if (pin.sha256!=S.applicationDigest(script)) throw "script changed during build"
        foreach (name in names)
            if (pin.dependencies[name]!=S.applicationDigest(dependency(script,name)))
                throw "dependency changed during build"
        local data=sqgi.json.stringify(pin)+"\n"
        if (data.len()>4096) throw "application manifest exceeds 4 KiB"
        if (!GLib.file_set_contents(manifest,data)) throw "cannot write application manifest"
    }
    local read=function(manifest) {
        local pin
        try {pin=S.parseJson(S.readSecret(manifest))}
        catch (_) {throw "cannot read application manifest"}
        if (!endswith(manifest,".squeeze") || typeof pin!="table" ||
            !("version" in pin) || typeof pin.version!="integer" || !("sha256" in pin))
            throw "invalid application manifest"
        local spec={script=manifest.slice(0,-8)+".nut",sha256=pin.sha256,dependencies={}}
        if (pin.version==1 && pin.len()==2) return spec
        if (pin.version!=2 || pin.len()!=3 || !("dependencies" in pin) ||
            typeof pin.dependencies!="table" || !pin.dependencies.len() || pin.dependencies.len()>32)
            throw "invalid application manifest"
        foreach (name,digest in pin.dependencies)
            spec.dependencies[dependency(spec.script,name)]<-digest
        return spec
    }
    return {build=build,read=read,dependency=dependency}
}
