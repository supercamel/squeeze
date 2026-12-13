return function(S) {
    local GLib=import("GLib"), Gio=import("Gio")
    local days=["Mon","Tue","Wed","Thu","Fri","Sat","Sun"]
    local months=["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"]
    S.httpDate <- function(d) {
        return format("%s, %02d %s %04d %02d:%02d:%02d GMT",
            days[d.get_day_of_week()-1], d.get_day_of_month(), months[d.get_month()-1],
            d.get_year(),d.get_hour(),d.get_minute(),d.get_second())
    }
    // Compression is opt-in and performed once at startup for fixed assets.
    local gzip=function(data) {
        local z=Gio.ZlibCompressor.new(Gio.ZlibCompressorFormat.gzip,5)
        local out=Gio.MemoryOutputStream.new_resizable()
        local conv=Gio.ConverterOutputStream.new(out,z)
        local n=conv.write_bytes(GLib.Bytes.new(data),null)
        if (n!=data.len()) throw "short compression write"
        conv.close(null)
        return out.steal_as_bytes().get_data()
    }
    local etag=function(data) {
        return "\""+GLib.compute_checksum_for_bytes(GLib.ChecksumType.sha256,GLib.Bytes.new(data))+"\""
    }
    local gzipAllowed=function(value) {
        foreach (s in split(value.tolower(),",")) {
            local part=S.trim(s)
            if (part=="gzip") return true
            local sep=part.find(";")
            if (sep==null || S.trim(part.slice(0,sep))!="gzip") continue
            local q=S.trim(part.slice(sep+1))
            if (q=="q=1" || q=="q=1." || q=="q=1.0" || q=="q=1.00" || q=="q=1.000") return true
            if (q.find("q=0.")==0 && q.len()<=7) {
                try {return S.number(q.slice(4),10,999)>0} catch (_) {return false}
            }
        }
        return false
    }
    // All offsets at or beyond EOF have the same effect. Saturate at the
    // representation size and still validate the rest of the decimal digits.
    local offset=function(text,size) {
        if (!text.len()) S.fail(416)
        local n=0
        foreach (c in text) {
            if (c<48 || c>57) S.fail(416)
            if (n<size) n=n*10+c-48
        }
        return n<size?n:size
    }
    local byteRange=function(value,size) {
        if (value.len()<6 || value.slice(0,6).tolower()!="bytes=" || value.find(",")!=null) return null
        local dash=value.find("-",6)
        if (dash==null) return null
        local a=value.slice(6,dash), b=value.slice(dash+1)
        local start=0, end=size-1
        if (!a.len()) {
            start=size-offset(b,size)
        } else {
            start=offset(a,size)
            if (b.len()) end=offset(b,size)
        }
        if (end>=size) end=size-1
        if (start>end) S.fail(416)
        return [start,end]
    }
    S.byteRange <- function(value,size) {
        if (typeof size!="integer" || size<0 || size>922337203685477580)
            throw "invalid representation size"
        return byteRange(value,size)
    }
    // Register immutable byte strings. No path from a request reaches the filesystem.
    S.asset <- function(data,mime,compress=false) {
        local tag=etag(data)
        local packed=compress && data.len()?gzip(data):null
        local packedTag=packed?etag(packed):null
        return function(req,res) {
            local h=req.headers, range="range" in h && req.method=="GET"
            local useGzip=packed && !range && "accept-encoding" in h && gzipAllowed(h["accept-encoding"])
            local selected=useGzip?packedTag:tag
            local cache=false
            foreach (pair in res.headers) if (pair[0].tolower()=="cache-control") cache=true
            if (!cache) res.header("Cache-Control","no-cache")
            res.header("ETag",selected).header("Accept-Ranges","bytes")
            if (packed) res.header("Vary","Accept-Encoding")
            if ("if-none-match" in h) {
                foreach (candidate in split(h["if-none-match"],",")) {
                    local t=S.trim(candidate)
                    if (t=="*" || t==selected || t=="W/"+selected) return res.status(304)
                }
            }
            if (range && (!("if-range" in h) || h["if-range"]==tag)) {
                local r
                try {r=byteRange(h.range,data.len())}
                catch (_) {return res.status(416).header("Content-Range","bytes */"+data.len())}
                if (r) {
                    res.status(206).header("Content-Range","bytes "+r[0]+"-"+r[1]+"/"+data.len())
                    return res.bytes(data.slice(r[0],r[1]+1),mime)
                }
            }
            if (useGzip) res.header("Content-Encoding","gzip")
            return res.bytes(useGzip?packed:data,mime)
        }
    }
}
