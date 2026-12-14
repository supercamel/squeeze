// Fixed entry point for one application. Its startup record arrives on
// the supervisor pipe, separately from the executable arguments and env.
local GLib=import("GLib")
local dir=import("system").paths.get("script_dir",GLib.path_get_dirname(__FILE__))
local S=import(dir+"/../squeeze.nut")
S.worker(null)
