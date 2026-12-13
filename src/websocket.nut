return function(S) {
    local GLib=import("GLib")
    local octet=array(256)
    for (local i=0;i<256;++i) octet[i]=format("%c",i)
    local u16=@(n) octet[(n>>8)&255]+octet[n&255]
    // Text messages may contain NUL, so avoid C string validation APIs.
    S.utf8 <- function(s) {
        local need=0, lo=128, hi=191
        foreach (c in s) {
            if (need) {
                if (c<lo || c>hi) return false
                lo=128; hi=191; --need
            } else if (c<128) continue
            else if (c>=194 && c<=223) need=1
            else if (c>=224 && c<=239) {
                need=2
                if (c==224) lo=160
                if (c==237) hi=159
            } else if (c>=240 && c<=244) {
                need=3
                if (c==240) lo=144
                if (c==244) hi=143
            } else return false
        }
        return need==0
    }
    S.acceptKey <- function(key) {
        if (key.len()!=24) S.fail()
        local bytes=GLib.base64_decode(key)
        if (bytes==null || bytes.len()!=16 || GLib.base64_encode(bytes)!=key) S.fail()
        local hash=GLib.compute_checksum_for_string(GLib.ChecksumType.sha1,
            key+"258EAFA5-E914-47DA-95CA-C5AB0DC85B11",-1)
        local digest=""
        for (local i=0;i<40;i+=2) digest+=octet[hash.slice(i,i+2).tointeger(16)]
        return GLib.base64_encode(digest)
    }
    S.checkSocketOrigin <- function(req,route) {
        if (!("origin" in req.headers)) {
            if (route.requireOrigin) S.fail(403)
            return
        }
        local value=req.headers.origin
        if ("sameOrigin" in route && route.sameOrigin) {
            if (!S.sameOrigin(req,value)) S.fail(403)
        } else if (route.origins.find(value)==null) S.fail(403)
    }
    S.handshake <- function(req,route) {
        local h=req.headers
        if (req.method!="GET" || !req.upgrade || h.upgrade.tolower()!="websocket" ||
            !("sec-websocket-key" in h)) S.fail()
        if (!("sec-websocket-version" in h) || h["sec-websocket-version"]!="13") S.fail(426)
        S.checkSocketOrigin(req,route)
        local key=S.acceptKey(h["sec-websocket-key"])
        local selected=""
        if ("sec-websocket-protocol" in h) {
            local offered=S.list(h["sec-websocket-protocol"])
            foreach (p in route.protocols) if (offered.find(p)!=null) {
                selected="Sec-WebSocket-Protocol: "+p+"\r\n"
                break
            }
        }
        if (route.protocols.len() && !selected.len()) S.fail()
        return "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n"+
               "Upgrade: websocket\r\nSec-WebSocket-Accept: "+key+"\r\n"+selected+"\r\n"
    }
    S.frame <- function(op,data) {
        local n=data.len(), head=octet[128+op]
        if (n<126) head+=octet[n]
        else if (n<=65535) head+=octet[126]+u16(n)
        else head+=octet[127]+u16(0)+u16(0)+u16(n>>16)+u16(n)
        return head+data
    }
    local validCode = @(n) (n>=1000 && n<=1014 && n!=1004 && n!=1005 && n!=1006) ||
                             (n>=3000 && n<=4999)
    local unmask = function(data,key) {
        local blocks=[], block=""
        foreach (i,c in data) {
            block+=octet[c ^ key[i%4]]
            if (block.len()==128) {blocks.append(block); block=""}
        }
        blocks.append(block)
        return S.concat(blocks)
    }
    local invalid=function(code=1002) {throw {wsError=code}}
    S.WebSocket <- class {
        conn=null
        closed=false
        reading=false
        rates=null
        recheck=null
        constructor(stream,limiter=null,permissionCheck=null) {
            conn=stream
            rates=limiter
            recheck=permissionCheck
        }
        function debit(key,size) {
            if (rates) try {rates.payload(conn.peer,key,size)}
            catch (_) {invalid(1008)}
        }
        async function send(data,binary=false) {
            if (closed || data.len()>conn.limits.messageBytes || (!binary && !S.utf8(data)))
                throw "invalid message"
            try {
                if (recheck && !recheck()) invalid(1008)
                debit("download",data.len())
            }
            catch (e) {await close(1008);throw e}
            await conn.send(S.frame(binary?2:1,data))
        }
        async function close(code=1000,reason="") {
            if (closed) return
            if (!validCode(code) || reason.len()>123 || !S.utf8(reason)) throw "invalid close"
            closed=true
            if (conn.audit && code>=1002 && code<=1014)
                conn.audit.record("ws",code,conn.requestId)
            await conn.send(S.frame(8,u16(code)+reason))
        }
        async function receive() {
            if (closed) return null
            if (reading) throw "concurrent receive"
            reading=true
            local message=null
            try {
                message=await readMessage()
                if (message!=null && recheck && !recheck()) invalid(1008)
            }
            catch (e) {
                reading=false
                if (typeof e=="table" && "wsError" in e) {
                    await close(e.wsError)
                    return null
                }
                throw e
            }
            reading=false
            return message
        }
        async function readMessage() {
            local parts=[], kind=0, remaining=conn.limits.messageBytes
            conn.arm(conn.limits.idleMs)
            while (true) {
                local h=await conn.exact(2)
                local fin=h[0]&128, op=h[0]&15, n=h[1]&127
                if ((h[0]&112) || !(h[1]&128) || (op>2 && op<8) || op>10) invalid()
                if (op>=8 && (!fin || n>125)) invalid()
                if (op<8 && ((kind && op) || (!kind && !op))) invalid()
                // Charge once per data message and for each ping or pong.
                // A continuation belongs to an already admitted message.
                if (rates && op!=0 && op!=8 && !rates.message(conn.peer)) invalid(1008)
                if (n>=126) {
                    local wide=n==127, length=await conn.exact(wide?8:2)
                    if (wide && (length[0]&128)) invalid()
                    n=0
                    foreach (c in length) {
                        n=n*256+c
                        if (n>remaining) invalid(1009)
                    }
                    if (n<(wide?65536:126)) invalid()
                }
                if (op<8 && (n>remaining || parts.len()>=conn.limits.fragments)) invalid(1009)
                if (op!=8) debit("upload",n)
                local mask=await conn.exact(4)
                local payload=unmask(await conn.exact(n),mask)
                if (op==8) {
                    if (n==1 || (n>1 && !validCode(payload[0]*256+payload[1]))) invalid()
                    if (n>2 && !S.utf8(payload.slice(2))) invalid(1007)
                    closed=true
                    await conn.send(S.frame(8,payload))
                    return null
                }
                if (op==9) {debit("download",n);await conn.send(S.frame(10,payload)); continue}
                if (op==10) continue
                if (op) kind=op
                remaining-=n
                parts.append(payload)
                if (fin) {
                    local data=S.concat(parts)
                    if (kind==1 && !S.utf8(data)) invalid(1007)
                    return {data=data,binary=kind==2}
                }
            }
        }
    }
}
