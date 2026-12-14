// Relay RFC 6455 frames with their original masking keys. Neither hop
// negotiates extensions. Only an authenticated 101 switches protocols.
return function(S) {
    local fields=function(pairs) {
        local result={}
        foreach (pair in pairs) {
            if (pair[0] in result) throw "duplicate WebSocket response header"
            result[pair[0]]<-pair[1]
        }
        return result
    }
    local handshake=function(req,h) {
        foreach (k in ["content-length","transfer-encoding","sec-websocket-extensions"])
            if (k in h) throw "invalid WebSocket response"
        if (h.connection.tolower()!="upgrade" || h.upgrade.tolower()!="websocket" ||
            h["sec-websocket-accept"]!=S.acceptKey(req.headers["sec-websocket-key"]))
            throw "invalid WebSocket response"
        local protocols=[]
        if ("sec-websocket-protocol" in h) {
            local name=h["sec-websocket-protocol"]
            if (!S.token(name)) throw "invalid WebSocket protocol"
            protocols.append(name)
        }
        return S.handshake(req,{sameOrigin=true,requireOrigin=true,protocols=protocols})
    }
    local relay=async function(input,output,client,rates,recheck) {
        local upload=input==client, limits=client.limits, parts=0, remaining=limits.messageBytes
        while (true) {
            input.arm(limits.idleMs)
            local header=await input.exact(2)
            local fin=header[0]&128, op=header[0]&15, n=header[1]&127
            if ((header[0]&112) || ((header[1]&128)!=0)!=upload ||
                (op>2 && op<8) || op>10 || (op>=8 && (!fin || n>125)) ||
                (op<8 && ((parts && op) || (!parts && !op)))) throw "invalid frame"
            if (n>=126) {
                local wide=n==127, data=await input.exact(wide?8:2)
                header+=data
                n=0
                foreach (c in data) {
                    n=n*256+c
                    if (n>remaining) throw "message too large"
                }
                if (n<(wide?65536:126)) throw "noncanonical length"
            }
            if (op<8) {
                if (n>remaining || ++parts>limits.fragments) throw "message too large"
                remaining-=n
                if (fin) {parts=0;remaining=limits.messageBytes}
            }
            if (op==8 && n==1) throw "invalid close"
            if (upload && op && op!=8 && !rates.message(client.peer)) throw "message rate exceeded"
            rates.payload(client.peer,upload?"upload":"download",n)
            local body=await input.exact(n+(upload?4:0))
            if (recheck && !recheck()) throw "access expired"
            if (op==8) {
                // Leave the reverse direction time to deliver the close reply.
                input.arm(2000)
                output.arm(2000)
            }
            await output.send(header+body)
            if (op==8) return
        }
    }
    S.proxyWebSocket <- async function(conn,req,upstream,request,server,recheck) {
        try {
            upstream.arm(server.limits.handshakeMs)
            await upstream.send(request)
            local status=await upstream.line(server.limits.headerBytes,502)
            if (!startswith(status,"HTTP/1.1 101 ")) throw "upgrade refused"
            local pairs=await upstream.readFields({bytes=server.limits.headerBytes-status.len()-2,
                                                  count=server.limits.headers})
            local head=handshake(req,fields(pairs))
            conn.checkTime()
            if (recheck && !recheck()) S.fail(403)
            conn.committed=true
            conn.arm(server.limits.writeMs)
            await conn.send(head)
            local left=relay(conn,upstream,conn,server.rates,recheck)
            local right=relay(upstream,conn,conn,server.rates,recheck)
            await sqgi.race([left,right])
            await left
            await right
        } catch (_) {
            upstream.abort()
            if (!conn.committed) S.fail(502)
            conn.abort()
            return
        }
        upstream.abort()
    }
}
