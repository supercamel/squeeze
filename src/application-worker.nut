// Fixed entry point for one application. Its startup record arrives on
// the supervisor pipe, separately from the executable arguments and env.
local GLib=import("GLib")
local S=import(GLib.path_get_dirname(__FILE__)+"/../squeeze.nut")
S.worker(null)
