local GLib=import("GLib")
local root=GLib.getenv("SQGI_APP_SHARE")+"/squeeze/src"
local appdir=GLib.getenv("SQGI_APPDIR")
if (appdir && GLib.DIR_SEPARATOR_S=="/")
    GLib.setenv("PATH",appdir+"/usr/bin:"+GLib.getenv("PATH"),true)
import(root+"/commands.nut")(root,vargv,true)
