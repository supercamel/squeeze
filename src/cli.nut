local GLib=import("GLib")
local root=GLib.path_get_dirname(GLib.canonicalize_filename(__FILE__,null))
import(root+"/commands.nut")(root,vargv,false)
