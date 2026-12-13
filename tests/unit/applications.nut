// Configuration errors must be detected before any listener is published.
local GLib=import("GLib"), Gio=import("Gio")
local T=import(GLib.path_get_dirname(__FILE__)+"/checks.nut"), S=T.S
local group=S.Applications(), script=__FILE__
local reject=function(options,expected) {
    options.script<-script
    if (!("production" in options)) options.production<-false
    T.rejects(@() group.add("site",options),expected,expected)
}
T.section("application configuration and worker policies")
T.rejects(@() group.run(),"no runnable applications","empty group")
T.rejects(@() group.status("missing"),"unknown application","unknown status")
foreach (name in [false,0,"","a b","a/b",T.repeat("z",65)])
    T.rejects(@() group.add(name,{}),"invalid application name or key","name")
T.rejects(@() group.add("site",null),"expected application configuration","no options")
T.rejects(@() group.add("site",{}),"missing application script","missing script")
foreach (path in ["",script+".missing",GLib.path_get_dirname(script)])
    T.rejects(@() group.add("site",{script=path}),"application needs a regular file","script path")
reject({unknown=true},"unknown application option")
foreach (opts in [false,[],{workerEnv={}},{linuxSandbox="read-only"},{linuxSandbox=null}])
    reject({pool=opts},"application pools have fixed environment and sandbox policies")
foreach (addr in ["localhost","0.0.0.0","::",""]) reject({host=addr},"use a concrete application address")
reject({host="192.0.2.1"},"public applications require TLS")
foreach (port in [-1,65536,"80",null]) reject({port=port},"invalid listener")
reject({limits=null},"expected a table of limits")
reject({limits={responseBytes=0}},"invalid limit: responseBytes")
T.section("private settings and file bounds")
foreach (value in [true,1,null,{},[],"a\x00b",T.repeat("x",4097)])
    reject({settings={value=value}},"invalid application setting")
foreach (key in ["","a=b",T.repeat("a",65)]) {
    local settings={}
    settings[key]<-"text"
    reject({settings=settings},"invalid application name or key")
}
local many={}, large={}
for (local i=0;i<65;++i) many["f"+i]<-"x"
for (local i=0;i<16;++i) large["f"+i]<-T.repeat("x",4096)
foreach (v in [null,[],many]) {
    reject({settings=v},"invalid application settings")
    reject({files=v},"invalid application files")
}
reject({settings=large},"application configuration too large")
foreach (v in [{},{path=script},{maxBytes=1},{path=script,maxBytes=0},{path=script,maxBytes="5"},{path=script,maxBytes=9}])
    reject({limits={responseBytes=8},files={a=v}},"invalid application file limit")
reject({files={a={path=script+".missing",maxBytes=5}}},"application needs a regular file")
reject({files={a={path=script,maxBytes=5,other=true}}},"unknown application option")
reject({files={a={path=script,maxBytes=32,stream=1}}},"invalid file mode")
reject({files={a={path=script,maxBytes=1073741825,stream=true}}},"invalid application file limit")
T.section("application budgets, dependencies and data sources")
foreach (k in ["connections","handlers","handshakes","webSockets","bodyReaders",
              "producers","requestBytes","outputBytes","codecBytes"]) {
    for (local i=1;i<=64;++i) {
        local budget={}
        budget[k]<-i*7+i-1
        local splitLimits=S.partition({},budget,i)
        T.equal(splitLimits[k],7,"worker share")
        T.check(splitLimits[k]*i<=budget[k],"total cap")
    }
}
T.equal(S.partition({handlers=1},{handlers=40},4).handlers,1,"tighter worker limit")
reject({budget={handlers=1}},"invalid application budget")
reject({budget={headerMs=1000}},"unknown application option")
reject({production=1},"invalid production option")
T.rejects(@() group.add("site",{script=script}),"production requires a script pin","default pin requirement")
reject({production=true},"production requires a script pin")
reject({sha256=T.repeat("z",64)},"invalid SHA-256 pin")
reject({sha256=T.repeat("0",64)},"application integrity mismatch")
reject({dependencies=[]},"invalid dependencies")
reject({dependencies={[script]=T.repeat("1",64)}},"duplicate dependency")
reject({secrets=[]},"invalid application secrets")
reject({secrets={missing=script+".missing"}},"application needs a regular file")
reject({upstreams=[]},"invalid upstreams")
foreach (item in [{},{host="localhost",port=80},{host="127.0.0.1",port=0},
        {host="::1",port=65536},{host="192.0.2.1",port=1234}])
    reject({upstreams={app=item}},"expected fixed loopback upstream")
T.section("TLS and worker startup record")
foreach (tls in [{},{certificate=script},{private_key=script},{certificate=script,private_key=script,minTls="1.0"},
                 {certificate=script,private_key=script,http2=1}])
    reject({tls=tls},"invalid application TLS configuration")
reject({tls={http3=true}},"unknown application option")
reject({tls={certificate=script,private_key=script+".missing"}},"application needs a regular file")
local read=function(s) {
    return S.workerSetup(Gio.MemoryInputStream.new_from_bytes(GLib.Bytes.new(s)))
}
foreach (s in ["","0000000","00000001","00000009{}"])
    T.rejects(@() read(s),"incomplete application configuration","short startup record")
foreach (s in ["00000000","00065537","99999999","-0000001"," 0000001","00000a01"])
    T.rejects(@() read(s),"invalid application configuration","invalid length")
T.check(!group.pools.len() && !group.slots && !group.ready(),"no published listeners")
group.stop()
T.rejects(@() group.add("site",{}),"application setup is closed","setup closed")
T.finish()
