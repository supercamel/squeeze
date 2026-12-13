// A preopened file only needs the descriptor after startup. This suite
// also runs without the optional worker or Linux sandbox libraries.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local suite=async function() {
    T.section("preopen configuration and limits")
    local app=S.StandaloneServer().allow_loopback(), expected=GLib.file_get_contents(__FILE__)
    foreach (n in [null,false,-1,0,1.2,app.limits.responseBytes+1])
        T.rejects(@() app.open_file(__FILE__,n),"invalid file configuration","bad size")
    foreach (name in [null,1,""])
        T.rejects(@() app.open_file(name,5),"expected nonempty string","invalid path")
    T.rejects(@() app.open_file("a\x00z",5),"embedded NUL in configuration","NUL path")
    local unavailable="cannot preopen a regular file within the configured limit"
    T.rejects(@() app.open_file(__FILE__,expected.len()-1),unavailable,"initial oversize")
    T.rejects(@() app.open_file(__FILE__+".missing",64),unavailable,"missing")
    T.rejects(@() app.open_file(GLib.path_get_dirname(__FILE__),64),unavailable,"directory")
    T.equal(app.files.len(),0,"failed registrations own no streams")
    T.section("concurrent reads, repeated reads and shutdown")
    local page=app.open_file(__FILE__,expected.len())
    for (local round=0;round<3;++round) {
        local jobs=[]
        for (local i=0;i<16;++i) jobs.append(page.read())
        foreach (job in jobs) {
            local data=await job
            T.equal(data,expected,"complete independent response")
        }
    }
    app.listen(0)
    T.rejects(@() app.open_file(__FILE__,4096),"invalid file configuration","registration after listen")
    local last=page.read()
    app.stop()
    app.stop()
    local finished=await last
    T.equal(finished,expected,"in-flight read completed")
    T.check(page.input==null && !app.files.len(),"stream released")
    local status=0
    try {await page.read()} catch (e) {status=e.httpError}
    T.equal(status,503,"closed reader never reopens")
    T.rejects(@() app.open_file(__FILE__,2048),"invalid file configuration","closed server")
}
T.run(suite)
