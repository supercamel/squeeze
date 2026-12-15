// A project declares only the files that travel with site.nut.
return function(S,root) {
    local GLib=import("GLib"), Gio=import("Gio")
    local validName=function(name) {
        if (typeof name!="string" || !name.len() || name.len()>40) return false
        foreach (i,c in name) {
            if (c>=65 && c<=90 || c>=97 && c<=122) continue
            if (i && (c>=48 && c<=57 || c==45)) continue
            return false
        }
        return true
    }
    local create=function(name) {
        if (!validName(name) || name.tolower()=="squeeze")
            throw "Choose a project name starting with a letter, using letters, numbers and hyphens."
        local dir=Gio.File.new_for_path(name)
        if (dir.query_exists(null)) throw name+" already exists. Choose a new directory."
        dir.make_directory(null)
        dir.get_child("public").make_directory(null)
        local write=function(path,data) {
            if (!GLib.file_set_contents(name+"/"+path,data)) throw "Could not create "+path
        }
        write("squeeze.json",sqgi.json.stringify({name=name,version="1.0.0",dependencies=["public/welcome.txt"]})+"\n")
        local template=root+"/packaging/"
        local manifest=S.parseJson(GLib.file_get_contents(template+"sqgipkg.json"))
        manifest.name=name
        manifest.id="org.example."+name.tolower().replace("-","_")
        write("sqgipkg.json",sqgi.json.stringify(manifest,2)+"\n")
        write("main.nut",GLib.file_get_contents(template+"main.nut.in"))
        write("site.nut",@"
local GLib = import(""GLib"")
local dir = GLib.path_get_dirname(__FILE__)
local share=GLib.getenv(""SQGI_APP_SHARE"")
if (share && GLib.file_test(share+""/site.nut"",GLib.FileTest.is_regular)) dir=share
local page = GLib.file_get_contents(dir + ""/public/welcome.txt"")

return function(app) {
    app.get(""/"", { public = true }, @(req) page)
    app.get(""/api/hello/:name"", { public = true, output = { hello = ""string"" } },
            @(req) { hello = req.params.name })
}
".slice(1))
        write("public/welcome.txt","Welcome to "+name+"!\nTry /api/hello/Sam for JSON.\n")
        write("test.nut",@"
return function(register) {
    local routes = {}
    register({ get = function(path, policy, handler) { routes[path] <- handler } })
    local greet = routes[""/api/hello/:name""]
    assert(greet({params = {name = ""Sam""}}).hello == ""Sam"")
}
".slice(1))
        write("deploy.sh", @"#!/bin/sh
set -eu
cd ""$(dirname ""$0"")""
squeeze test
squeeze build
sudo squeeze deploy ""$@""
")
        write(".gitignore","site.squeeze\ndist/\n")
        write("AGENTS.md",@"
# Working on this Squeeze project

- Edit `site.nut` for routes. Keep its registration function. The CLI starts the listener and `main.nut` starts the packaged app.
- Declare access, input limits and output fields on each route. Keep private data out of public responses. For a boolean use `output = { ok = ""bool"" }` and return `{ ok = true }`.
- Extend `test.nut` for new behavior. Run `sqgicheck site.nut test.nut`, `squeeze test` and `squeeze build` here. Exercise changed routes with `squeeze dev` on loopback.
- List runtime files in `squeeze.json`. Use `sqgipkg.json` for distribution settings. Leave generated `site.squeeze` and `dist/` to the build tools.

[Route policies](https://squeeze.readthedocs.io/en/latest/reference/routes/) · [Schema types](https://squeeze.readthedocs.io/en/latest/reference/json/) · [Squeeze topic index](https://squeeze.readthedocs.io/en/latest/llms.txt)
".slice(1))
        write("README.md","# "+name+"\n\nRun 'squeeze dev' and open the address it prints.\n"+
            "Edit site.nut and public/welcome.txt. List additional runtime files in squeeze.json.\n"+
            "Run 'squeeze package' for Linux or 'squeeze package --target windows' for Windows.\n"+
            "Edit sqgipkg.json for distribution settings. main.nut starts the packaged app.\n"+
            "Run 'squeeze test' and 'squeeze build'. On Ubuntu with Squeeze installed, deploy with\n"+
            "'sudo squeeze deploy --domain YOUR_DOMAIN --email YOUR_EMAIL --agree-tos'.\n"+
            "This publishes the site and accepts the certificate authority subscriber agreement.\n")
        print("Created "+name+"\n  cd "+name+"\n  squeeze dev\n")
    }
    local read=function(dir,required) {
        local path=dir+"/squeeze.json"
        if (!GLib.file_test(path,GLib.FileTest.is_regular)) {
            if (required) throw "No squeeze.json here. Run squeeze new my-app, then cd my-app."
            return []
        }
        local project
        try {project=S.parseJson(GLib.file_get_contents(path))}
        catch (_) {throw "Cannot parse squeeze.json. Check the JSON syntax."}
        if (typeof project!="table" || !("name" in project) || !validName(project.name) ||
            !("dependencies" in project) || typeof project.dependencies!="array" ||
            project.dependencies.len()>32) throw "Expected a name and dependencies array in squeeze.json."
        return project.dependencies
    }
    return {create=create,read=read}
}
