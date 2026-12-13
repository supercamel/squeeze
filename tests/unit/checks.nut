// Counts checked cases. A rejected call passes only for its intended error.
local GLib=import("GLib")
local T={
    S=import(GLib.path_get_dirname(__FILE__)+"/../../squeeze.nut"),
    count=0, group="", start=0
    function section(name) {
        if (group!="") print(format("  %7d  %s\n",count-start,group))
        start=count
        group=name
    }
    function check(ok,label) {
        if (!ok) throw group+" failed at "+label
        ++count
    }
    function equal(actual,expected,label) {
        if (actual!=expected) throw group+" failed at "+label+" (expected "+expected+", got "+actual+")"
        ++count
    }
    function rejects(fn,expected,label) {
        try {fn()}
        catch (e) {
            local error=typeof e=="table" && "httpError" in e?e.httpError:e
            equal(error,expected,label)
            return
        }
        throw group+" accepted "+label+" (expected "+expected+")"
    }
    function finish() {
        section("")
        print("PASS "+count+" checks\n")
    }
    function field(res,key) {
        foreach (h in res.headers) if (h[0].tolower()==key) return h[1]
        return null
    }
    function parse(target="/",extra=[],method="GET",lim=null) {
        local lines=[method+" "+target+" HTTP/1.1","Host: example.test"]
        lines.extend(extra)
        return S.parseHead(lines,lim==null?S.defaults:lim)
    }
    function repeat(str,n) {
        local out=""
        while (n) {
            if (n&1) out+=str
            n=n>>1
            if (n) str+=str
        }
        return out
    }
}
return T
