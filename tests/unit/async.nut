// The async tests use the real Squeeze byte reader/writer on a deterministic
// local stream. Packet boundaries and short writes are fixed by each test.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/checks.nut"), S=T.S
// Exhaustive transcript suites reuse the same simulated address.
T.bulkRates <- {requests={rate=100000,burst=100000},requestsPerIp={rate=100000,burst=100000}}
T.Pipe <- class {
    ip="127.0.0.1"
    function get_remote_address() {return this}
    function get_address() {return this}
    function to_string() {return ip}
    pieces=null
    pos=0
    width=32768
    sent=null
    readGate=null
    readGateAt=0
    writeGate=null
    capacity=null
    mode="error"
    closes=0
    shutdowns=0
    constructor(input=[],maxWrite=32768) {
        pieces=input
        width=maxWrite
        sent=[]
    }
    function get_input_stream() {return this}
    function get_output_stream() {return this}
    function get_socket() {return this}
    function close() {++closes}
    async function close_async(priority) {++shutdowns}
    async function read_bytes_async(n,priority) {
        if (readGate && pos>=readGateAt) await readGate
        local data=pos==pieces.len()?"":pieces[pos++]
        if (data.len()>n) throw "invalid read fixture"
        return GLib.Bytes.new(data)
    }
    async function write_bytes_async(bytes,priority) {
        if (writeGate) await writeGate
        local n=bytes.get_size()
        if (n>32768) throw "oversized native write"
        if (n>width) n=width
        if (capacity!=null) {
            if (!capacity && mode!="zero") throw "write interrupted"
            if (n>capacity) n=capacity
            capacity-=n
        }
        if (n) sent.append(bytes.get_data().slice(0,n))
        return n
    }
    function output() {return S.concat(sent)}
}
T.stream <- function(pieces,options={},width=32768) {
    return S.Stream(T.Pipe(pieces,width),S.limits(options))
}
T.chop <- function(s,width) {
    local pieces=[]
    for (local i=0;i<s.len();i+=width)
        pieces.append(i+width>=s.len()?s.slice(i):s.slice(i,i+width))
    return pieces
}
// Wait for a state transition, not an assumed number of main loop iterations.
T.until <- async function(ready,label) {
    local deadline=GLib.get_monotonic_time()+2000000
    while (!ready()) {
        if (GLib.get_monotonic_time()>deadline) throw "timed out waiting for "+label
        await sqgi.sleep(1)
    }
}
T.run <- function(suite,timeoutMs=30000) {
    local loop=GLib.MainLoop.new(null,false), done=false, failed=false, error=null
    local watchdog=sqgi.timeout_add(timeoutMs,function() {loop.quit();return false})
    suite().then(function(_) {done=true;loop.quit()},
                 function(e) {failed=true;error=e;done=true;loop.quit()})
    if (!done) loop.run()
    if (!done) throw "test timed out in "+T.group
    sqgi.source_remove(watchdog)
    if (failed) {
        if (error==null) throw T.group+": rejected without a reason"
        if (typeof error=="table" && "httpError" in error)
            throw T.group+": unexpected HTTP "+error.httpError
        throw error
    }
    T.finish()
}
return T
