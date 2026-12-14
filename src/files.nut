// Files published by a trusted writer may change between requests.
return function(S) {
    local Gio=import("Gio"), GLib=import("GLib")
    S.publicName <- function(s,extra="-_.+~") {
        if (!s.len() || s.len()>255 || s[0]==46) return false
        foreach (i,c in s) {
            if ((c>=48 && c<=57) || (c>=65 && c<=90) || (c>=97 && c<=122)) continue
            if (!c || extra.find(s.slice(i,i+1))==null) return false
        }
        return true
    }
    local openPublic=function(root,path) {
        local keys="standard::type,standard::size,standard::is-symlink,id::file,time::modified,time::modified-usec"
        if (path.len()<2 || path[0]!=47 || path.slice(-1)=="/" || path.find("//")!=null) S.fail(404)
        local name=root, file=null, before=null, parts=split(path.slice(1),"/")
        if (!parts.len() || parts.len()>24) S.fail(404)
        foreach (i,part in parts) {
            if (!S.publicName(part)) S.fail(404)
            name+="/"+part
            file=Gio.File.new_for_path(name)
            before=file.query_info(keys,Gio.FileQueryInfoFlags.nofollow_symlinks,null)
            local expected=i==parts.len()-1?Gio.FileType.regular:Gio.FileType.directory
            if (before.get_is_symlink() || before.get_file_type()!=expected) S.fail(404)
        }
        local stream=file.read(null), opened
        try {opened=stream.query_info(keys,null)}
        catch (e) {stream.close(null);throw e}
        if (opened.get_file_type()!=Gio.FileType.regular || !stream.can_seek() ||
            before.get_attribute_string("id::file")!=opened.get_attribute_string("id::file")) {
            stream.close(null)
            S.fail(404)
        }
        return {stream=stream,info=opened}
    }
    // The caller owns the trusted, read-only root and selects the MIME type.
    S.sendFile <- function(req,res,root,path,mime="application/octet-stream") {
        if (req.method!="GET" && req.method!="HEAD") S.fail(405)
        if (!GLib.path_is_absolute(root)) throw "expected an absolute document root"
        local f
        try {f=openPublic(root,path)} catch (e) {S.fail(404)}
        local input=f.stream, meta=f.info, size=meta.get_size()
        // Admission or framing can fail before the stream producer starts.
        local charge=res.charge
        charge.pendingStream={abort=function(){try {input.close(null)} catch (_) {}}}
        local when=meta.get_attribute_uint64("time::modified")
        local date=S.httpDate(GLib.DateTime.new_from_unix_utc(when))
        local tag="\""+when+"-"+meta.get_attribute_uint32("time::modified-usec")+"-"+size+"\""
        res.header("Accept-Ranges","bytes").header("Last-Modified",date).header("ETag",tag)
        local h=req.headers, from=0, length=size
        if ("if-none-match" in h) {
            foreach (v in split(h["if-none-match"],",")) {
                local t=S.trim(v)
                if (t==tag || t=="*" || t=="W/"+tag) return res.status(304)
            }
        } else if ("if-modified-since" in h && h["if-modified-since"]==date) {
            return res.status(304)
        }
        if ("range" in h && (!("if-range" in h) || h["if-range"]==tag || h["if-range"]==date)) {
            local pair
            try {pair=S.byteRange(h.range,size)}
            catch (_) {return res.status(416).header("Content-Range","bytes */"+size)}
            if (pair) {
                from=pair[0]
                length=pair[1]-from+1
                res.status(206).header("Content-Range","bytes "+from+"-"+pair[1]+"/"+size)
            }
        }
        if (req.method=="HEAD" || !length) {
            charge.pendingStream=null
            input.close(null)
        } else if (from && !input.seek(from,GLib.SeekType.set,null)) S.fail(503)
        local limits=charge.server.limits
        local width=min(65536,min(limits.responseBytes,min(limits.outputBytes,limits.outputBytesPerIp)))
        width=min(width,limits.codecBytes)
        return res.stream(async function(write) {
            charge.pendingStream=null
            if (!length) return
            local left=length
            try {
                while (left>0) {
                    if (req.cancelled) throw "closed"
                    local bytes=await input.read_bytes_async(min(width,left),0)
                    local n=bytes.get_size()
                    if (!n) throw "short file"
                    await write(bytes.get_data())
                    left-=n
                }
            } catch (e) {input.close(null);throw e}
            input.close(null)
        },mime,length)
    }
}
