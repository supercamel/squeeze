// Reuse sqgipkg3's v3 resolver and build engine with a pre-provisioned
// runtime. No dependency downloads or target compiler on the user's machine.
local GLib=import("GLib")
local tools=vargv[0], tree=vargv[1]
local Resolve=import(tools+"/sqgipkg3_lib/resolve.nut")
local Cli=import(tools+"/sqgipkg3_lib/cli.nut")
local engine=Resolve.create_engine()
local parsed=Cli.parse(vargv.slice(2))
local opts=Resolve.resolve(engine,Resolve.load_manifest(engine,"sqgipkg.json"),parsed)
local staged={}
local entry=engine.stage_app_scripts(opts,tree,staged)
if (opts.platform=="windows") {
    engine.stage_windows_extra_files(opts,tree,staged)
    engine.finalize_packaged_scripts(opts,tree)
    local script=engine.write_nsis_script(opts,tree)
    engine.run_process(["makensis","-V2",engine.basename(script)],"building installer",opts.output_dir)
} else {
    local id=engine.desktop_app_id(opts)
    engine.stage_extra_files(opts,tree,staged)
    engine.write_apprun(opts,tree,entry)
    engine.write_desktop_file(tree,id,opts.name,opts)
    engine.write_icon(tree,id,opts.desktop_icon)
    engine.finalize_packaged_scripts(opts,tree)
}
