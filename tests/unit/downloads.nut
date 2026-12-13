// The file is larger than each permitted write. Read it through one handle
// with independent offsets and verify that no interrupted reply owns a slot.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/async.nut"), S=T.S
local noop=function(req,res){}
local suite=async function() {
    T.section("explicit download contract")
    local app=S.StandaloneServer({responseBytes=97,outputBytes=2048},T.bulkRates)
    app.allow_hosts(["test"])
    foreach (v in [true,0,-1,null,1.5,1073741825,"1024"]) {
        T.rejects(@() app.get("/",{bodyBytes=0,downloadBytes=v},noop),"invalid route option","invalid cap")
        T.rejects(@() app.open_download(__FILE__,v),"invalid file configuration","invalid file cap")
    }
    T.rejects(@() app.get("/",{bodyBytes=0,output="string",downloadBytes=1},noop),
        "conflicting response contracts","no JSON replacement")
    T.rejects(@() app.get("/",{bodyBytes=1,downloadBytes=1},noop),
        "downloads require GET and bodyBytes=0","no upload")
    T.rejects(@() app.post("/",{bodyBytes=0,downloadBytes=1},noop),
        "downloads require GET and bodyBytes=0","GET only")
    local data=GLib.file_get_contents(__FILE__), n=data.len()
    T.rejects(@() app.open_download(__FILE__,n-1),
        "cannot preopen a regular file within the configured limit","initial file size")
    local serve=app.open_download(__FILE__,n)
    local opts={public=true,bodyBytes=0,downloadBytes=n}
    app.get("/",opts,serve)
    app.get("/smaller",{public=true,bodyBytes=0,downloadBytes=n-1},serve)
    app.get("/untyped",{public=true,bodyBytes=0},serve)
    app.get("/empty",opts,function(req,res){res.bytes("")})
    app.get("/raw",opts,function(req,res){res.bytes("a\x00"+"b")})
    app.get("/unknown",opts,function(req,res){res.stream(noop)})
    app.get("/wrong",opts,function(req,res){res.text("text")})
    app.get("/inline",opts,function(req,res){res.header("Content-Disposition","inline").bytes("x")})
    app.get("/secret",{authenticated=true,bodyBytes=0,downloadBytes=n},serve)
    app.authenticate(@(r) null)
    local wire=async function(path,extra="",method="GET",capacity=null) {
        local query=method+" "+path+" HTTP/1.1\r\nHost: test\r\n"+extra+"Connection: close\r\n\r\n"
        local pipe=T.Pipe([query],73)
        pipe.capacity=capacity
        await app.handle(S.Stream(pipe,app.limits),null)
        return pipe.output()
    }
    local inspect=function(msg,status,body,length) {
        local sep=msg.find("\r\n\r\n")
        T.check(sep!=null && startswith(msg,"HTTP/1.1 "+status+" "),"status "+status)
        T.equal(msg.slice(sep+4),body,"payload")
        T.check(msg.find("Content-Length: "+length+"\r\n")!=null,"known length")
        if (status==200 || status==206) {
            T.check(msg.find("Content-Disposition: attachment\r\n")!=null,"download only")
            T.check(msg.find("Content-Type: application/octet-stream\r\n")!=null,"binary")
            T.check(msg.find("Cache-Control: no-store\r\n")!=null,"no default cache")
        }
    }
    foreach (route in ["/smaller","/untyped","/unknown","/wrong","/inline"])
        inspect(await wire(route),500,"",0)
    inspect(await wire("/secret"),403,"",0)
    inspect(await wire("/empty"),200,"",0)
    inspect(await wire("/raw"),200,"a\x00"+"b",3)
    T.section("HEAD, ranges, fallback without validator")
    inspect(await wire("/","Range: bytes=4-9\r\n","HEAD"),200,"",n)
    inspect(await wire("/","Range: bytes=4-9\r\nIf-Range: \"old\"\r\n"),200,data,n)
    inspect(await wire("/","Range: bytes="+n+"-\r\n"),416,"",0)
    inspect(await wire("/","Range: bytes=-8\r\n"),206,data.slice(-8),8)
    T.section("shared descriptor under concurrent seeks and interrupted sends")
    local expected=await wire("/")
    inspect(expected,200,data,n)
    local header=expected.len()-n
    local rounds=GLib.getenv("SQUEEZE_LONG")=="1"?100:5
    for (local round=0;round<rounds;++round) {
        local jobs=[]
        foreach (offset in [0,49,97,203]) {
            local at=offset+round
            jobs.append(wire("/","Range: bytes="+at+"-"+(at+381)+"\r\n"))
        }
        foreach (i,offset in [0,49,97,203]) {
            local at=offset+round
            inspect(await jobs[i],206,data.slice(at,at+382),382)
        }
        foreach (cut in [0,1,96,97,98,283]) {
            local partial=await wire("/","","GET",header+cut)
            T.equal(partial.slice(header),data.slice(0,cut),"interrupted download")
            T.check(!app.producers && !app.handlers && !app.outputBytes && !app.downloads.len() &&
                !app.files[0].pending,"all reservations released")
        }
    }
    inspect(await wire("/"),200,data,n)
    local source=app.files[0]
    app.stop()
    T.check(source.input==null && !app.files.len(),"descriptor released")
    T.rejects(@() app.open_download(__FILE__,n),"invalid file configuration","no reopening")
}
T.run(suite,90000)
