// The file mapping compiler in SQGI 0.3.17-19 embeds absolute build paths.
// Supply logical filenames so existing apps using __FILE__ remain relocatable.
local GLib=import("GLib")
foreach (path in vargv) {
    local script=compilestring(GLib.file_get_contents(path),path)
    writeclosuretofile(path,script)
}
