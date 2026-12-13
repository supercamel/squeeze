// Two live SQGI pools. Large settings exercise the startup pipe beyond a
// single small read. The child also checks which variables and files it got.
local GLib=import("GLib"), Gio=import("Gio")
local dir=GLib.path_get_dirname(__FILE__)
local T=import(dir+"/unit/checks.nut"), S=T.S
local root=dir+"/apps/"
GLib.setenv("APP_PARENT_ONLY","parent",true)
local group=S.Applications()
local common={workers=1,watchdogMs=15000,graceMs=2000}
local value="A"
for (local i=0;i<12;++i) value+=value
local add=function(role) {
    local settings={role=role,APP_LABEL=role,message="one\ntwo"}
    settings[role]<-role+"-only"
    for (local i=0;i<11;++i) settings["payload"+i]<-value
    local files={}
    files[role]<-{path=root+role+".txt",maxBytes=32}
    local port=group.add(role,{production=false,script=root+"site.nut",files=files,settings=settings,pool=common})
    // Even a replacement must receive the original configuration.
    settings.role="other"
    files[role].path=root+"missing"
    return port
}
T.section("application listeners and input configuration")
local idle=S.Applications()
local unused=idle.add("idle",{production=false,script=root+"site.nut",pool={workers=64,memoryMiB=32768}})
T.rejects(@() idle.add("extra",{production=false,script=root+"site.nut"}),"too many application workers","aggregate worker limit")
idle.stop()
idle.stop()
T.check(idle.pools.idle.socket==null && idle.pools.idle.startup==null,"stop before run releases listener and settings")
T.rejects(@() idle.run(),"no runnable applications","stopped group cannot run")
local a=add("a"), b=add("b")
T.check(a!=b && a>0 && b>0,"distinct ephemeral ports")
T.check(!group.ready(),"no worker ready before run")
T.equal(common.len(),3,"caller's pool settings unchanged")
T.rejects(@() group.add("a",{}),"duplicate application","unique app name")
local request=async function(port,host,route,status,body) {
    local client=Gio.SocketClient.new()
    client.set_enable_proxy(false)
    client.set_timeout(5)
    local conn=await client.connect_to_host_async("127.0.0.1",port)
    local query="GET "+route+" HTTP/1.1\r\nHost: localhost:"+host+"\r\nConnection: close\r\n\r\n"
    local n=await conn.get_output_stream().write_bytes_async(GLib.Bytes.new(query),0)
    T.equal(n,query.len(),"request sent")
    local reply=""
    while (reply.len()<65536) {
        local part=await conn.get_input_stream().read_bytes_async(4096,0)
        if (!part.get_size()) break
        reply+=part.get_data()
    }
    conn.close(null)
    T.check(startswith(reply,"HTTP/1.1 "+status+" "),"expected response status "+status)
    if (body!=null) T.check(endswith(reply,"\r\n\r\n"+body),"expected own application response")
}
local run=async function() {
    while (!group.ready()) await sqgi.sleep(25)
    T.check(group.status("a").ready && group.status("b").workers==1,"per-app readiness and size")
    T.rejects(@() group.add("c",{}),"application setup is closed","no change while serving")
    local old=group.pools.a.slots[0].child, other=group.pools.b.slots[0].child
    T.check(old.get_identifier()!=other.get_identifier(),"separate process IDs")
    T.section("private settings, files, routes, listener authority and module state")
    await request(a,a,"/",200,"a 1 apples")
    await request(b,b,"/",200,"b 1 oranges")
    await request(a,a,"/b",404,null)
    await request(b,b,"/a",404,null)
    await request(a,b,"/",421,null)
    await request(b,a,"/",421,null)
    await request(a,a,"/a",200,"local")
    await request(b,b,"/b",200,"local")
    T.section("one application restarts while its sibling keeps serving")
    old.force_exit()
    await request(b,b,"/",200,"b 2 oranges")
    while (group.pools.a.slots[0].child==old || !group.ready()) await sqgi.sleep(25)
    T.check(group.pools.b.slots[0].child==other,"unaffected process retained")
    T.equal(group.status("b").restarts,0,"unaffected restart count")
    T.equal(group.status("a").restarts,1,"single restart")
    await request(a,a,"/",200,"a 1 apples")
    await request(b,b,"/",200,"b 3 oranges")
}
local problem="timed out waiting for isolated workers"
local timer=sqgi.timeout_add(45000,function(){group.stop();return false})
run().then(function(_){problem=null;group.stop()},function(e){problem=e;group.stop()})
group.run()
if (problem!=null) throw problem
sqgi.source_remove(timer)
foreach (_,pool in group.pools) {
    T.check(pool.socket==null && pool.startup==null && pool.slots[0].child==null,"released on shutdown")
}
T.check(!group.ready(),"stopped")
T.finish()
