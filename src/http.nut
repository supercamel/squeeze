// HTTP syntax and message framing. All limits are measured in wire bytes.
return function(S) {
    local Gio = import("Gio"), GLib=import("GLib")
    S.defaults <- {
        connections = 128, handlers = 64, streams = 8, requests = 100, headers = 64, headerBytes = 16384,
        targetBytes = 4096, bodyBytes = 1048576, chunks = 1024,
        requestBytes = 16777216, requestBytesPerIp = 4194304, codecBytes = 33554432,
        outputBytes = 33554432, outputBytesPerIp = 8388608,
        responseBytes = 4194304, messageBytes = 65536, fragments = 128,
        headerMs = 10000, bodyMs = 30000, writeMs = 30000,
        handlerMs = 30000, handshakeMs = 10000, idleMs = 60000,
        eventQueue = 256, eventsPerSecond = 20,
        handlersPerIp = 16, webSockets = 32, webSocketsPerIp = 8,
        handshakes = 32, handshakesPerIp = 4,
        bodyReaders = 32, bodyReadersPerIp = 8,
        producers = 16, producersPerIp = 4, shutdownMs = 10000
    }
    S.limits <- function(options) {
        if (typeof options!="table") throw "expected a table of limits"
        local result = clone S.defaults
        foreach (k,v in options) {
            if (!(k in result) || typeof v != "integer" || v < 1 || v > 1073741824)
                throw "invalid limit: " + k
            result[k] = v
        }
        return result
    }
    S.reason <- {
        [100]="Continue", [101]="Switching Protocols", [200]="OK", [201]="Created",
        [202]="Accepted", [204]="No Content", [205]="Reset Content", [206]="Partial Content",
        [301]="Moved Permanently", [302]="Found", [303]="See Other", [304]="Not Modified",
        [307]="Temporary Redirect", [308]="Permanent Redirect", [400]="Bad Request",
        [401]="Unauthorized", [403]="Forbidden", [404]="Not Found", [405]="Method Not Allowed",
        [408]="Request Timeout", [409]="Conflict", [411]="Length Required",
        [413]="Content Too Large", [414]="URI Too Long", [415]="Unsupported Media Type",
        [416]="Range Not Satisfiable", [417]="Expectation Failed", [421]="Misdirected Request",
        [422]="Unprocessable Content",
        [426]="Upgrade Required", [429]="Too Many Requests", [431]="Request Header Fields Too Large",
        [500]="Internal Server Error", [501]="Not Implemented", [502]="Bad Gateway",
        [503]="Service Unavailable", [504]="Gateway Timeout",
        [505]="HTTP Version Not Supported"
    }
    local fail = function(status = 400) { throw {httpError=status} }
    S.fail <- fail
    // Application exceptions never supply free-form wire status text.
    S.errorCode <- function(err) {
        if (typeof err!="table" || !("httpError" in err)) return 500
        local code=err.httpError
        return typeof code=="integer" && code>=400 && code<=599?code:500
    }
    // Cover every wire byte, including non-ASCII input.
    local hex=array(256,-1)
    foreach (i,c in "0123456789abcdef") hex[c]=i
    foreach (i,c in "ABCDEF") hex[c]=10+i
    local alnum=array(127,false)
    foreach (c in "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") alnum[c]=true
    local tokenChars=clone alnum, targetChars=clone alnum
    foreach (c in "!#$%&'*+-.^_`|~") tokenChars[c]=true
    foreach (c in "-._~!$%&'()*+,;=:@/?") targetChars[c]=true
    local token = function(s) {
        if (typeof s != "string" || !s.len()) return false
        foreach (c in s) if (c<33 || c>126 || !tokenChars[c]) return false
        return true
    }
    S.token <- token
    local field = function(s) {
        if (typeof s != "string") return false
        foreach (c in s) if ((c < 32 && c != 9) || c > 126) return false
        return true
    }
    S.field <- field
    // HTTP optional whitespace is exactly SP and HTAB.
    S.trim <- @(s) s.strip(" \t")
    S.list <- function(s) {
        local result=[], start=0
        while (true) {
            local comma=s.find(",",start)
            local item=S.trim(comma==null?s.slice(start):s.slice(start,comma))
            if (!token(item)) fail()
            result.append(item)
            if (comma==null) return result
            start=comma+1
        }
    }
    // Compare before multiplication, even for inputs exceeding 64-bit integers.
    S.number <- function(s, radix, limit, status=413) {
        if (!s.len()) fail()
        local n=0
        foreach (c in s) {
            local d=hex[c]
            if (d < 0 || d >= radix) fail()
            if (d>limit || n>(limit-d)/radix) fail(status)
            n=n*radix+d
        }
        return n
    }
    local validLabel = function(label) {
        foreach (c in label) if (c!=45 && !alnum[c]) return false
        return true
    }
    local authority = function(host) {
        if (typeof host!="string" || !host.len() || !field(host)) fail()
        local end=0
        if (host[0]==91) {
            local bracket=host.find("]")
            if (bracket==null) fail()
            local ip=Gio.InetAddress.new_from_string(host.slice(1,bracket))
            if (!ip || ip.get_family()!=Gio.SocketFamily.ipv6) fail()
            end=bracket+1
        } else {
            local colon=host.find(":")
            end=colon==null?host.len():colon
            if (!end || end>254) fail()
            // An absolute domain may end in one root dot.
            local domain=host.slice(0,host[end-1]==46?end-1:end)
            foreach (label in domain.split(".")) {
                if (!label.len() || label.len()>63 || label[0]==45 ||
                    label[label.len()-1]==45 || !validLabel(label)) fail()
            }
        }
        if (end<host.len() && (host[end]!=58 || !S.number(host.slice(end+1),10,65535,400))) fail()
    }
    S.authority <- authority
    local targetText = function(s) {
        foreach (c in s) if (c<33 || c>126 || !targetChars[c]) return false
        return true
    }
    local checkSegments = function(s,end) {
        local dots=0
        for (local i=0; i<s.len(); ++i) {
            local c=s[i]
            if (c==37) {
                if (i+2>=s.len()) fail()
                local a=hex[s[++i]], b=hex[s[++i]]
                c=a*16+b
                if (a<0 || b<0 || c<32 || c==127 || (i<end && (c==47 || c==92))) fail()
            }
            if (i<end) {
                if (c==47) {
                    if (dots==1 || dots==2) fail()
                    dots=0
                } else if (c==46) ++dots
                else dots=4
            }
        }
        if (dots==1 || dots==2) fail()
    }
    local target = function(s,method) {
        if (s=="*" && method=="OPTIONS") return {path=s,query=""}
        if (!s.len() || s[0]!=47 || !targetText(s)) fail()
        local q=s.find("?"), end=q==null?s.len():q
        // Only an escape or a segment starting with a dot needs decoding checks.
        if (s.find("%")!=null || s.find("/.")!=null) checkSegments(s,end)
        return {path=s.slice(0,end),query=q==null?"":s.slice(q+1)}
    }
    S.parseHead <- function(lines,lim) {
        if (!lines.len()) fail()
        if (lines.len()-1>lim.headers) fail(431)
        local size=2
        foreach (line in lines) {
            size+=line.len()+2
            if (size>lim.headerBytes) fail(431)
            if (!field(line)) fail()
        }
        local line=lines[0], a=line.find(" ")
        if (a==null || a>32) fail()
        local method=line.slice(0,a)
        if (!token(method)) fail()
        local b=line.find(" ",a+1)
        if (b==null) fail()
        if (b-a-1>lim.targetBytes) fail(414)
        local uri=line.slice(a+1,b), version=line.slice(b+1)
        if (version!="HTTP/1.1" && version!="HTTP/1.0") fail(505)
        local parts=target(uri,method), h={}
        for (local i=1;i<lines.len();++i) {
            local raw=lines[i], colon=raw.find(":")
            if (colon==null) fail()
            local key=raw.slice(0,colon)
            if (!token(key)) fail()
            local name=key.tolower(), val=S.trim(raw.slice(colon+1))
            if (name in h) {
                // Only combine known list-valued fields. Never guess about framing.
                if (["accept","accept-language","accept-encoding","cache-control","connection",
                     "if-none-match","sec-websocket-protocol"].find(name)==null) fail()
                h[name]+=","+val
            } else h[name]<-val
        }
        local modern=version=="HTTP/1.1"
        if ("host" in h) authority(h.host)
        else if (modern) fail()
        local chunked="transfer-encoding" in h
        if (chunked && (!modern || "content-length" in h || h["transfer-encoding"].tolower()!="chunked")) fail()
        if ("trailer" in h) fail()
        local length="content-length" in h ? S.number(h["content-length"],10,lim.bodyBytes) : 0
        local keep=modern, upgrade=false
        if ("connection" in h) {
            local flags=S.list(h.connection.tolower())
            foreach (flag in flags) {
                if (flag=="close") keep=false
                else if (flag=="upgrade") upgrade=true
                else if (flag!="keep-alive" && flag!="te") fail()
            }
        }
        if (upgrade!=("upgrade" in h) || (upgrade && (!keep || chunked || length))) fail()
        if ("expect" in h && (!modern || h.expect.tolower()!="100-continue" || upgrade)) fail(417)
        return {
            method=method, target=uri, version=version, path=parts.path, query=parts.query,
            headers=h, body="", length=length, chunked=chunked, keep=keep, upgrade=upgrade,
            params={}, cancelled=false, json=function(){return S.parseJson(this.body)}
        }
    }
    S.Response <- class {
        code=200
        headers=null
        body=""
        producer=null
        streamLength=null
        download=false
        secure=false
        issuedCookies=null
        charge=null
        project=null
        projected=null
        strict=false
        constructor(tls=false,budget=null) { headers=[];secure=tls;charge=budget }
        function status(n) { code=n; return this }
        function header(name,value) { headers.append([name,value]); return this }
        function addCookie(name,value,options,remove) {
            if (strict && (("secure" in options && !options.secure) ||
                ("httpOnly" in options && !options.httpOnly) ||
                ("sameSite" in options && options.sameSite=="None"))) throw "unsafe production cookie"
            local encoded=S.cookieHeader(name,value,options,secure,remove)
            local pair=["Set-Cookie",encoded]
            if (issuedCookies==null) issuedCookies={}
            issuedCookies[pair]<-encoded
            headers.append(pair)
            return this
        }
        function cookie(name,value,options={}) {return addCookie(name,value,options,false)}
        function clear_cookie(name,options={}) {
            return addCookie(name,"",options,true)
        }
        function bytes(data,mime="application/octet-stream") {
            if (charge) charge.output(data.len())
            body=data
            return header("Content-Type",mime)
        }
        function text(data) { return bytes(data,"text/plain; charset=utf-8") }
        function json(value,selection=null) {
            if (project && selection!=null) throw "route already declares response schema"
            if (strict && !project) throw "missing JSON response schema"
            if (project) value=project(value)
            else if (selection!=null) value=S.pickFields(value,selection)
            local encoded=sqgi.json.stringify(value)
            if (project) projected=encoded
            return bytes(encoded,"application/json")
        }
        function checkPolicy(downloadBytes=null) {
            if (downloadBytes!=null) {
                if (code!=200 && code!=206) {
                    if (producer || body.len()) throw "unexpected download body"
                    return
                }
                local n=producer?streamLength:body.len(), mime=null
                foreach (pair in headers) {
                    local name=pair[0].tolower()
                    if (name=="content-type") mime=pair[1]
                    if (name=="content-disposition" || name=="content-encoding")
                        throw "reserved download header"
                }
                if (mime!="application/octet-stream" || typeof n!="integer" || n<0 ||
                    n>downloadBytes || (producer && body.len())) throw "invalid download"
                header("Content-Disposition","attachment")
                download=true
                return
            }
            if (!project && !strict) return
            if (producer) throw "unexpected response stream"
            if (!body.len()) return
            local mime=null
            foreach (pair in headers) if (pair[0].tolower()=="content-type") mime=pair[1]
            if (project) {
                if (body!=projected || mime!="application/json") throw "expected projected JSON response"
            } else if (mime!="text/plain; charset=utf-8") throw "expected plain text response"
        }
        function stream(fn,mime="application/octet-stream",length=null) {
            if (typeof fn!="function" || (length!=null && (typeof length!="integer" || length<0)))
                throw "invalid response stream"
            producer=fn
            streamLength=length
            return header("Content-Type",mime)
        }
    }
    local reserved={}
    foreach (key in ["content-length","transfer-encoding","connection","upgrade","trailer",
                     "keep-alive","proxy-connection","te"]) reserved[key]<-true
    // IMF-fixdate has one-second resolution. Cache just the last UTC second,
    // refreshing on backward clock changes as well as forward ones.
    local dateSecond=null, dateLine=null
    local currentDate=function() {
        local now=GLib.get_real_time()/1000000
        if (now!=dateSecond) {
            dateLine="Date: "+S.httpDate(GLib.DateTime.new_from_unix_utc(now))+"\r\n"
            dateSecond=now
        }
        return dateLine
    }
    // Prepare only the built-in defaults, never application or request data.
    // Match BOTH immutable strings, since applications can edit header pairs.
    local outgoing=null, incoming=null
    local prepareDefaults=function() {
        local pairs=S.Security({}).common, encoded={}, parsed={}
        pairs.append(["Cache-Control","no-store"])
        pairs.append(["Content-Type","text/plain; charset=utf-8"])
        pairs.append(["Content-Type","application/json"])
        foreach (pair in pairs) {
            local k=pair[0], v=pair[1]
            if (!token(k) || !field(v)) throw "invalid default header"
            local name=k.tolower()
            foreach (key in [k,name]) {
                local raw=key+": "+v
                if (!(key in encoded)) encoded[key]<-{name=name,lines={}}
                encoded[key].lines[v]<-raw+"\r\n"
                parsed[raw]<-[name,v]
            }
        }
        outgoing=encoded
        incoming=parsed
    }
    S.parseResponseField <- function(raw) {
        if (incoming==null) prepareDefaults()
        if (raw in incoming) return clone incoming[raw]
        local colon=raw.find(":")
        if (colon==null || !field(raw)) throw "invalid upstream header"
        local name=raw.slice(0,colon)
        if (!token(name)) throw "invalid upstream header"
        return [name.tolower(),S.trim(raw.slice(colon+1))]
    }
    S.serialize <- function(res,version,keep,lim,multiplexed=false) {
        if (version!="HTTP/1.1" && version!="HTTP/1.0") throw "invalid response version"
        local code=res.code, n=res.body.len()
        if (typeof code!="integer" || code<200 || code>599 || typeof res.body!="string" ||
            n>lim.responseBytes || res.headers.len()>lim.headers) throw "invalid response"
        local empty=code==204 || code==205 || code==304
        if ((empty && (n || res.producer)) || (n && res.producer)) throw "invalid response body"
        if (res.streamLength!=null && (typeof res.producer!="function" ||
            typeof res.streamLength!="integer" || res.streamLength<0)) throw "invalid response stream"
        local reason=code in S.reason?S.reason[code]:""
        local status=version+" "+code+" "+reason+"\r\n"
        local lines=[status], size=status.len()+2, seen={}
        if (outgoing==null) prepareDefaults()
        foreach (pair in res.headers) {
            local k=pair[0], v=pair[1]
            local known=k in outgoing?outgoing[k]:null
            local name
            if (known && v in known.lines) {
                name=known.name
                local line=known.lines[v]
                lines.append(line)
                size+=line.len()
            } else {
                if (!token(k) || !field(v)) throw "invalid response header"
                name=k.tolower()
                size+=k.len()+v.len()+4
                lines.append(k).append(": ").append(v).append("\r\n")
            }
            if (name in reserved || (name in seen && name!="set-cookie"))
                throw "reserved or repeated header"
            seen[name]<-true
            if (size>lim.headerBytes) throw "response headers too large"
        }
        if (!("date" in seen)) lines.append(currentDate())
        if (res.producer) {
            if (res.streamLength!=null) lines.append("Content-Length: "+res.streamLength+"\r\n")
            else if (!multiplexed && version=="HTTP/1.1") lines.append("Transfer-Encoding: chunked\r\n")
        } else if (code!=204 && code!=304) lines.append("Content-Length: "+n+"\r\n")
        if (!keep) lines.append("Connection: close\r\n")
        local buf=lines.append("\r\n").join("")
        if (buf.len()>lim.headerBytes) throw "response headers too large"
        return buf
    }
}
