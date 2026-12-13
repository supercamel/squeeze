return function(S) {
    local GLib=import("GLib")
    // SQGI array.join copies by byte length, including embedded NULs.
    S.concat <- function(parts) {
        return parts.len()==1?parts[0]:parts.join("")
    }
    S.Stream <- class {
        raw=null
        io=null
        input=null
        output=null
        limits=null
        buffered=""
        offset=0
        timer=null
        deadline=null
        awaitingHead=false
        expired=false
        onAbort=null
        pendingControl=null
        pendingRead=null
        pendingWrite=null
        writing=false
        committed=false
        ready=false
        altSvc=null
        audit=null
        requestId=null
        request=null
        peer=null
        listenerHosts=null
        constructor(connection,settings,ip=null) {
            peer=ip==null?S.peerKey(connection.get_remote_address().get_address().to_string()):ip
            raw=connection
            limits=settings
            attach(connection)
        }
        function attach(stream) {
            io=stream
            input=io.get_input_stream()
            output=io.get_output_stream()
        }
        function disarm() {
            if (timer!=null) sqgi.source_remove(timer)
            timer=null
            deadline=null
        }
        function abort() {
            if (expired) return
            expired=true
            if (request) request.cancelled=true
            disarm()
            // Detach first. Cancellation can resume waiters synchronously.
            // HTTP/2 and WebSockets may have both directions in flight.
            local control=pendingControl, reader=pendingRead, writer=pendingWrite
            pendingControl=null
            pendingRead=null
            pendingWrite=null
            if (control) control.cancel("closed")
            if (reader) reader.cancel("closed")
            if (writer) writer.cancel("closed")
            try {raw.get_socket().close()} catch (_) {}
            if (onAbort) onAbort()
            onAbort=null
        }
        function timeout() {
            if (expired) return
            if (audit && ready && !committed) audit.record("http1",408,requestId)
            abort()
        }
        // The GLib timeout may still be queued when a callback returns.
        // Check the same absolute cutoff before accepting work or rearming.
        function checkTime() {
            if (deadline!=null && GLib.get_monotonic_time()>=deadline) timeout()
            if (expired) throw "closed"
        }
        function arm(ms) {
            local now=GLib.get_monotonic_time()
            if (deadline!=null && now>=deadline) timeout()
            if (expired) throw "closed"
            disarm()
            deadline=now+ms*1000
            local conn=this
            timer=sqgi.timeout_add(ms,function() {
                conn.timer=null
                conn.timeout()
                return false
            })
        }
        // Keep the original GIO task so cancellation reaches GCancellable.
        // Application tasks have separate ownership and are never cancelled here.
        async function control(task) {
            pendingControl=task
            try {await task}
            catch (e) {pendingControl=null;throw e}
            pendingControl=null
            checkTime()
        }
        async function readBlock() {
            checkTime()
            if (pendingRead) throw "read in progress"
            pendingRead=input.read_bytes_async(16384,0)
            local bytes
            try {bytes=await pendingRead}
            catch (e) {
                pendingRead=null
                if (expired) throw "closed"
                throw e
            }
            pendingRead=null
            checkTime()
            return bytes
        }
        async function fill() {
            local bytes=await readBlock()
            if (!bytes.get_size()) throw "eof"
            buffered=bytes.get_data()
            offset=0
        }
        async function line(limit,status) {
            if (expired) throw "closed"
            local pieces=[], bytes=0
            while (true) {
                if (offset==buffered.len()) await fill()
                local start=offset
                while (offset<buffered.len()) {
                    local c=buffered[offset++]
                    if (++bytes>limit) S.fail(status)
                    if (c==13) {
                        pieces.append(buffered.slice(start,offset-1))
                        if (offset==buffered.len()) await fill()
                        if (buffered[offset++]!=10) S.fail()
                        if (bytes+1>limit) S.fail(status)
                        return S.concat(pieces)
                    }
                    if ((c<32 && c!=9) || c>126) S.fail()
                }
                pieces.append(buffered.slice(start))
            }
        }
        async function exact(count) {
            if (expired) throw "closed"
            if (count>0 && count<=buffered.len()-offset) {
                local start=offset
                offset+=count
                return buffered.slice(start,offset)
            }
            local parts=[], reads=0
            while (count>0) {
                if (offset==buffered.len()) await fill()
                local left=buffered.len()-offset, n=count<left?count:left
                // One piece per set bit in the read count, even for one-byte reads.
                local data=buffered.slice(offset,offset+n)
                for (local k=++reads;(k&1)==0;k=k>>1) data=parts.pop()+data
                parts.append(data)
                offset+=n
                count-=n
            }
            return S.concat(parts)
        }
        async function send(data) {
            if (writing || expired) throw "stream unavailable"
            writing=true
            local pos=0
            try {
                while (pos<data.len()) {
                    checkTime()
                    local end=pos+32768
                    if (end>data.len()) end=data.len()
                    local bytes=GLib.Bytes.new(pos==0 && end==data.len()?data:data.slice(pos,end))
                    pendingWrite=output.write_bytes_async(bytes,0)
                    local n=await pendingWrite
                    pendingWrite=null
                    if (n<=0 || expired) throw "write failed"
                    checkTime()
                    pos+=n
                }
            } catch (e) {
                pendingWrite=null
                writing=false
                if (expired) throw "write failed"
                throw e
            }
            writing=false
        }
        async function readHead() {
            if (expired) throw "closed"
            if (offset==buffered.len()) await fill()
            local lines=[], remaining=limits.headerBytes
            // Complete in one read. parseHead validates every byte, including
            // stray CR or LF. Stop at the blank line, before any body/pipeline.
            local end=buffered.find("\r\n\r\n",offset)
            if (end!=null && end+4-offset<=remaining) {
                while (offset<=end) {
                    local eol=buffered.find("\r\n",offset)
                    if (eol==offset) S.fail()
                    if (lines.len()>limits.headers) S.fail(431)
                    lines.append(buffered.slice(offset,eol))
                    offset=eol+2
                }
                offset+=2
                return S.parseHead(lines,limits)
            }
            // Fragmented, oversized or NUL-containing input needs incremental
            // checks, including failure before waiting for the next read.
            while (true) {
                local value=await line(remaining,431)
                if (!value.len()) break
                if (lines.len()>limits.headers) S.fail(431)
                lines.append(value)
                remaining-=value.len()+2
            }
            return S.parseHead(lines,limits)
        }
        async function readBody(req,charge=null,maxBytes=null) {
            if (!req.chunked && !req.length) return ""
            if (charge && !req.chunked) charge.reserve(req.length)
            arm(limits.bodyMs)
            if ("expect" in req.headers) await send("HTTP/1.1 100 Continue\r\n\r\n")
            if (!req.chunked) return await exact(req.length)
            local parts=[], remaining=maxBytes==null?limits.bodyBytes:maxBytes
            while (true) {
                local size=S.number(await line(32,400),16,remaining)
                if (!size) {
                    if ((await line(2,400))!="") S.fail()
                    return S.concat(parts)
                }
                if (parts.len()>=limits.chunks) S.fail(413)
                if (charge) charge.reserve(size)
                remaining-=size
                parts.append(await exact(size))
                if ((await exact(2))!="\r\n") S.fail()
            }
        }
        async function reply(req,res,keep,rates=null) {
            local charge=res.charge
            if (charge) charge.output(res.body.len())
            local head=S.serialize(res,req.version,keep,limits)
            local producer=res.producer, remaining=res.streamLength
            if (rates && !producer && req.method!="HEAD") rates.payload(peer,"download",res.body.len())
            arm(limits.writeMs)
            committed=true
            if (!producer && req.method!="HEAD" && res.body.len()<=16384) {
                await send(head+res.body)
                return
            }
            await send(head)
            if (req.method=="HEAD") return
            if (!producer) {
                if (res.body.len()) await send(res.body)
                return
            }
            local chunked=remaining==null && req.version=="HTTP/1.1", conn=this, done=false
            local write=async function(data) {
                if (done || typeof data!="string" || data.len()>conn.limits.responseBytes)
                    throw "invalid stream chunk"
                if (!data.len()) return
                if (conn.writing) throw "stream unavailable"
                if (remaining!=null && data.len()>remaining) throw "stream length exceeded"
                if (charge) charge.output(data.len())
                try {
                    if (rates) rates.payload(conn.peer,"download",data.len())
                    if (chunked) await conn.send(format("%x\r\n",data.len())+data+"\r\n")
                    else await conn.send(data)
                    if (remaining!=null) remaining-=data.len()
                } catch (e) {
                    done=true
                    if (charge) charge.output(0)
                    throw e
                }
                if (charge) charge.output(0)
            }
            try { await producer(write) }
            catch (e) { done=true; throw e }
            if (done || writing || (remaining!=null && remaining!=0)) {
                done=true
                throw "incomplete stream"
            }
            done=true
            if (chunked) await send("0\r\n\r\n")
        }
    }
}
