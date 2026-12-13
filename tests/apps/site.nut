// Both applications use the same module. They must get separate state.
local GLib=import("GLib")
local visits=0
return function(app,settings,files) {
    local role=settings.role
    if (GLib.getenv("APP_PARENT_ONLY")!=null || GLib.getenv("APP_LABEL")!=null ||
        !(role in files) || files.len()!=1 || app.files.len()!=1 ||
        !(role in settings) || settings[role]!=role+"-only" || settings.APP_LABEL!=role ||
        settings.len()!=15 || settings.payload10.len()!=4096 || settings.message!="one\ntwo")
        throw "unexpected worker scope"
    local content=files[role]
    app.allow_loopback()
    if (!app.strict) throw "portable worker requires strict HTTP"
    app.get("/",{public=true,bodyBytes=0},async function(req,res) {
        local data=await content.read()
        res.text(role+" "+(++visits)+" "+data)
    })
    app.get("/"+role,{public=true,bodyBytes=0},function(req,res){res.text("local")})
}
