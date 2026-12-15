local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/checks.nut"), S=T.S
T.section("limit overrides and independent defaults")
foreach (k,v in S.defaults) {
    foreach (val in [1,2,1073741824,0,-1,1073741825,null,true,"10",1.5]) {
        local options={[k]=val}
        if (typeof val=="integer" && val>=1 && val<=1073741824)
            T.equal(S.limits(options)[k],val,k+"="+val)
        else T.rejects(@() S.limits(options),"invalid limit: "+k,k+"="+val)
    }
    local copy=S.limits({})
    copy[k]=0
    T.equal(S.defaults[k],v,k+" independent")
}

T.section("decimal and hexadecimal length boundaries")
// Independent formatter gives a round trip for numbers straddling powers of two.
local values=[0,1,2,3,9,10,99,100,999,1000,9999,10000]
for (local bit=4;bit<=30;++bit)
    foreach (offset in [-2,-1,0,1,2]) values.append((1<<bit)+offset)
foreach (n in values) {
    foreach (spec in [["%d",10],["%x",16],["%X",16]]) {
        foreach (prefix in ["","0","00000000"]) {
            local s=prefix+format(spec[0],n)
            foreach (delta in [-1,0,1]) {
                local limit=n+delta
                if (limit<0) continue
                local label=s+" radix="+spec[1]+" limit="+limit
                if (n>limit) T.rejects(@() S.number(s,spec[1],limit),413,label)
                else T.equal(S.number(s,spec[1],limit),n,label)
            }
        }
    }
}
foreach (radix in [10,16]) {
    local alphabet=radix==10?"0123456789":"0123456789abcdefABCDEF"
    for (local i=0;i<256;++i) {
        local ch=format("%c",i)
        if (i && alphabet.find(ch)!=null) continue
        foreach (value in [ch+"12","1"+ch+"2","12"+ch])
            T.rejects(@() S.number(value,radix,65535),400,format("radix=%d byte=%02x",radix,i))
    }
}
T.section("request target encoding, query separation and length")
local plain="abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~!$&'()*+,;=:@/?"
for (local i=0;i<256;++i) {
    local ch=i.tochar(), input="/a"+ch+"x", label=format("request byte %02x",i)
    if (i && plain.find(ch)!=null) T.equal(T.parse(input).target,input,label)
    else T.rejects(@() T.parse(input),i==32?505:400,label)
}
foreach (input in ["/%","/%x","/%xz","/x?y=%","/not/.%2e","/%2e./","/a%2Fb","/%5C"])
    T.rejects(@() T.parse(input),400,input)
foreach (spec in ["%02X","%02x"]) {
    for (local i=0;i<256;++i) {
        local esc="%"+format(spec,i)
        foreach (query in [true,false]) {
            local target=(query?"/items?x=":"/items/x")+esc+"z"
            local invalid=i<32 || i==127 || (!query && (i==47 || i==92))
            if (invalid) T.rejects(@() T.parse(target),400,target)
            else {
                local req=T.parse(target)
                T.check(req.path==(query?"/items":target) &&
                        req.query==(query?"x="+esc+"z":""),target)
            }
        }
    }
}
foreach (prefix in ["/","/a/","/a//"])
    foreach (dot in [".","%2e","%2E"])
        foreach (suffix in ["",".","%2E","%2e"])
            foreach (tail in ["","/","/x","?q=1"]) {
                local target=prefix+dot+suffix+tail
                T.rejects(@() T.parse(target),400,target)
            }
foreach (target in ["/.git","/a...","/.../x","/a.b?q=../","/a/.b","/?.","/x?x=1?y=2"])
    T.equal(T.parse(target).target,target,target)
foreach (n in [1,2,3,7,63,255,1024,4096]) {
    local target="/"+T.repeat("x",n-1), lim=S.limits({targetBytes=n})
    T.equal(T.parse(target,[],"GET",lim).target,target,"target at "+n)
    T.rejects(@() T.parse(target+"x",[],"GET",lim),414,"target over "+n)
}

T.section("authority and field counts")
foreach (host in [".","..","a..","a..:80",".x:80","a.-b","a.b-.", "a.-.b","a:3:4"])
    T.rejects(@() S.authority(host),400,host)
local longest=T.repeat(T.repeat("a",62)+".",2)+T.repeat(T.repeat("z",63)+".",2)
S.authority(longest+":443")
T.rejects(@() S.authority("a"+longest),400,"host exceeds 254 bytes")
foreach (size in [1,2,62,63,64,65]) {
    local label=T.repeat("a",size)
    foreach (host in [label,label+".test","test."+label+"."]) {
        local lines=["GET / HTTP/1.1","Host: "+host]
        if (size>63) T.rejects(@() S.parseHead(lines,S.defaults),400,"host "+host)
        else T.equal(S.parseHead(lines,S.defaults).headers.host,host,"host "+host)
    }
}
foreach (domain in ["localhost","10.0.0.1","[::1]","[2001:db8::8]"]) {
    foreach (port in ["0","00000","1","00080","443","65535","65536","99999999999999999999"]) {
        local host=domain+":"+port, lines=["GET / HTTP/1.1","Host:"+host]
        if (["1","00080","443","65535"].find(port)!=null)
            T.equal(S.parseHead(lines,S.defaults).headers.host,host,host)
        else T.rejects(@() S.parseHead(lines,S.defaults),400,host)
    }
}
for (local n=1;n<=64;++n) {
    local extra=[], lim=S.limits({headers=n})
    for (local i=1;i<n;++i) extra.append("X-"+i+": test")
    T.equal(T.parse("/",extra,"GET",lim).headers.len(),n,"fields at "+n)
    extra.append("One-More: yes")
    T.rejects(@() T.parse("/",extra,"GET",lim),431,"fields over "+n)
}
T.section("header case, whitespace and duplicate policy")
T.equal(S.trim(" \t x \t y \t"),"x \t y","horizontal whitespace only")
T.equal(S.trim(" \r\na\0b\n\t"),"\r\na\0b\n","preserve non-OWS bytes")
T.equal(S.list(" one,\t two  ,three ").join("/"),"one/two/three","trim each member")
foreach (value in ["",",",",a","a,","a,,b","a, \t ,b","a,\rb","a\0,b"])
    T.rejects(@() S.list(value),400,"invalid list member")
foreach (name in ["Host","Content-Length","Transfer-Encoding","Cookie","Authorization",
                  "Sec-WebSocket-Key","Accept","Accept-Language","Accept-Encoding","Cache-Control",
                  "If-None-Match","Sec-WebSocket-Protocol","Connection"]) {
    local k=name.tolower(), list=["accept","accept-language","accept-encoding","cache-control",
        "if-none-match","sec-websocket-protocol","connection"].find(k)!=null
    foreach (a in [name,k,name.toupper()]) foreach (b in [name,k,name.toupper()])
        foreach (ws in [""," ","\t"," \t "]) {
            local lines=["GET / HTTP/1.1"]
            if (k!="host") lines.append("Host: example.test")
            lines.append(a+":"+ws+"keep-alive"+ws)
            lines.append(b+":"+ws+"close"+ws)
            local label=a+" then "+b
            if (list) T.equal(S.parseHead(lines,S.defaults).headers[k],"keep-alive,close",label)
            else T.rejects(@() S.parseHead(lines,S.defaults),400,label)
        }
}
T.section("response statuses, lengths, framing and reserved fields")
local date="Sun, 06 Nov 1994 08:49:37 GMT"
foreach (version in ["HTTP/1.0","HTTP/1.1"]) foreach (keep in [false,true]) {
    for (local code=199;code<=600;++code) {
        local res=S.Response().status(code).header("Date",date)
        local encode=@() S.serialize(res,version,keep,S.defaults)
        local label=version+" "+code+" persistent="+keep
        if (code<200 || code>599) {
            T.rejects(encode,"invalid response",label)
            continue
        }
        local wire=encode()
        T.check(wire.find(version+" "+code+" ")==0 &&
            (wire.find("Content-Length: 0\r\n")!=null)==(code!=204 && code!=304) &&
            (wire.find("Connection: close\r\n")!=null)==!keep &&
            wire.slice(-4)=="\r\n\r\n",label)
        res.body="a\x00"+"b"
        if (code==204 || code==205 || code==304)
            T.rejects(encode,"invalid response body",label+" with body")
        else T.check(encode().find("Content-Length: 3\r\n")!=null,label+" with body")
    }
}
for (local i=0;i<256;++i) {
    local ch=format("%c",i), name="X-"+ch+"-tag", value="a"+ch+"b"
    local nameOK=i>=33 && i<=126 && "()<>@,;:\\\"/[]?={}".find(ch)==null
    local valueOK=i==9 || (i>=32 && i<=126)
    foreach (key in [false,true]) {
        local res=S.Response().header(key?name:"X-Test",key?"abc":value)
        local encode=@() S.serialize(res,"HTTP/1.1",true,S.defaults)
        local label=format("%s byte %02x",key?"name":"value",i)
        if (key?nameOK:valueOK) T.check(encode().find(key?name+": abc":"X-Test: "+value)!=null,label)
        else T.rejects(encode,"invalid response header",label)
    }
}
foreach (k in ["Content-Length","Transfer-Encoding","Connection","Upgrade","Trailer","Keep-Alive","Proxy-Connection","TE"])
    foreach (name in [k,k.tolower(),k.toupper()])
        T.rejects(@() S.serialize(S.Response().header(name,"1"),"HTTP/1.1",true,S.defaults),
                  "reserved or repeated header",name)
T.section("default response lines remain exact after application edits")
local policy=S.Security({}), prepared=S.Response().text("ok")
policy.apply(prepared,{secure=false,origin=null,preflight=false,cacheable=true})
local encode=@() S.serialize(prepared,"HTTP/1.1",true,S.defaults)
local original=encode()
foreach (bad in [null, false, 0, [], {}]) {
    local key=S.Response().header(bad,"no-store")
    local value=S.Response().header("Cache-Control",bad)
    T.rejects(@() S.serialize(key,"HTTP/1.1",true,S.defaults),"invalid response header","non-string key")
    T.rejects(@() S.serialize(value,"HTTP/1.1",true,S.defaults),"invalid response header","non-string value")
}
foreach (pair in prepared.headers) {
    local key=pair[0], value=pair[1]
    T.check(original.find(key+": "+value+"\r\n")!=null,"original "+key)
    pair[1]="custom"
    T.check(encode().find(key+": custom\r\n")!=null,"updated "+key)
    pair[1]=value+"\r\n"
    T.rejects(encode,"invalid response header","invalid value "+key)
    pair[1]=value
    pair[0]=key+" "
    T.rejects(encode,"invalid response header","invalid key "+key)
    pair[0]=key
    prepared.header(key.tolower(),value)
    T.rejects(encode,"reserved or repeated header","duplicate "+key)
    prepared.headers.pop()
}
local at=S.limits({headerBytes=original.len()})
T.equal(S.serialize(prepared,"HTTP/1.1",true,at).len(),at.headerBytes,"exact wire limit")
--at.headerBytes
T.rejects(@() S.serialize(prepared,"HTTP/1.1",true,at),"response headers too large","date counted")
prepared.header("dAtE",date)
local explicit=encode()
T.check(explicit.find("dAtE: "+date+"\r\n")!=null && explicit.find("\r\nDate: ")==null,"explicit date")
prepared.headers.pop()
local before=S.httpDate(GLib.DateTime.new_now_utc()), actual=encode(), after=S.httpDate(GLib.DateTime.new_now_utc())
T.check(actual.find("Date: "+before+"\r\n")!=null || actual.find("Date: "+after+"\r\n")!=null,"UTC date")

T.section("default wire headers are isolated across responses")
local wireDefaults=clone policy.common
wireDefaults.append(["Cache-Control","no-store"])
wireDefaults.append(["Content-Type","application/json"])
wireDefaults.append(["Content-Type","text/plain; charset=utf-8"])
foreach (entry in wireDefaults) {
    local key=entry[0], value=entry[1], lower=key.tolower()
    local names=[key,lower,key.toupper()]
    if (key=="Content-Type") names.append("CoNtEnT-tYpE")
    foreach (name in names) {
        local raw=name+": "+value
        local pair=S.parseResponseField(raw)
        T.check(pair[0]==lower && pair[1]==value,"parsed "+raw)
        pair[0]="other"
        pair[1]="changed"
        T.equal(S.parseResponseField(name+": custom")[1],"custom","edited value "+name)
        T.equal(S.parseResponseField(raw).join(": "),lower+": "+value,"fresh pair "+name)
        local reply=S.Response().header(name,value)
        local render=@() S.serialize(reply,"HTTP/1.1",true,S.defaults)
        T.check(render().contains("\r\n"+raw+"\r\n"),"preserve original casing")
        reply.headers[0][1]=value+"\0"
        T.rejects(render,"invalid response header","embedded NUL on cached key")
        reply.headers[0][1]=value
        reply.header(name==lower?key:lower,value)
        T.rejects(render,"reserved or repeated header","duplicate across case variants")
    }
}
foreach (bad in ["X-Frame-Options: DENY\0","Cache-Control: no-store\n","Content-Type : application/json"])
    T.rejects(@() S.parseResponseField(bad),"invalid upstream header","invalid variant")
T.finish()
