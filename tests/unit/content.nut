local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/checks.nut"), S=T.S
local serve=function(asset,headers,method="GET") {
    local res=S.Response()
    asset({method=method,headers=headers},res)
    return res
}
T.section("asset byte ranges, binary slices and response metadata")
local sample=""
for (local i=0;i<256;++i) sample+=format("%c",i)
foreach (size in [0,1,2,3,7,16,32,64,127,128,255,256]) {
    local data=sample.slice(0,size), asset=S.asset(data,"application/octet-stream")
    local full=serve(asset,{})
    T.check(full.code==200 && full.body==data && T.field(full,"accept-ranges")=="bytes","full "+size)
    local tag=T.field(full,"etag")
    local verify=function(spec,start,end) {
        local r=serve(asset,{range="bytes="+spec})
        local info=T.field(r,"content-range"), label="size="+size+" bytes="+spec
        if (end<=start) T.check(r.code==416 && r.body=="" && info=="bytes */"+size,label)
        else T.check(r.code==206 && r.body==data.slice(start,end) &&
            info=="bytes "+start+"-"+(end-1)+"/"+size && T.field(r,"etag")==tag,label)
    }
    for (local i=0;i<=size+1;++i) {
        verify(i+"-",i,size)
        verify("-"+i,i<=size?size-i:0,size)
        foreach (j in [0,i-1,i,i+1,size-1,size,size+1]) {
            if (j>=0) verify(i+"-"+j,i,j<size?j+1:size)
        }
    }
    foreach (v in ["*","W/"+tag,tag,"\"other\", "+tag]) {
        local r=serve(asset,{["if-none-match"]=v,range="bytes=0-0"})
        T.check(r.code==304 && r.body=="" && T.field(r,"etag")==tag,"validator "+v)
    }
    foreach (v in ["W/"+tag,"\"other\""]) {
        local r=serve(asset,{["if-range"]=v,range="bytes=0-1"})
        T.check(r.code==200 && r.body==data,"unmatched If-Range "+v)
    }
    foreach (v in ["pages=1-2","bytes=0-1,2-3"]) {
        local r=serve(asset,{range=v})
        T.check(r.code==200 && r.body==data,"unsupported range "+v)
    }
    T.equal(serve(asset,{range="bytes=1-2"},"HEAD").code,200,"HEAD ignores Range")
}
T.section("gzip negotiation and representation-specific ETags")
local asset=S.asset(sample,"application/octet-stream",true)
local plain=serve(asset,{}), gzip=serve(asset,{["accept-encoding"]="gzip"})
local tag=T.field(plain,"etag"), packedTag=T.field(gzip,"etag")
T.check(tag!=packedTag && gzip.body!=sample && T.field(gzip,"content-encoding")=="gzip","distinct tags")
foreach (accept in ["gzip","GZip","identity","br, gzip","gzip;q=0.001","gzip;q=0"]) {
    foreach (validator in [tag,packedTag,"*"]) {
        local r=serve(asset,{["accept-encoding"]=accept,["if-none-match"]=validator})
        local expected=accept=="identity" || accept=="gzip;q=0"?tag:packedTag
        T.check(T.field(r,"etag")==expected && T.field(r,"vary")=="Accept-Encoding" &&
                r.code==(validator=="*" || validator==expected?304:200),accept+" "+validator)
    }
}
local quality=function(q,expected) {
    local r=serve(asset,{["accept-encoding"]="br, GZip ; Q="+q})
    T.equal(T.field(r,"content-encoding"),expected?"gzip":null,"quality "+q)
}
for (local i=0;i<1000;++i) quality(format("0.%03d",i),i>0)
foreach (q in ["0","0.","0.0","1.01","0.1234","-1","2","none",""]) quality(q,false)
foreach (q in ["1","1.0","1.00","1.000","1."]) quality(q,true)

T.section("case-insensitive range units and large endpoints")
foreach (unit in ["bytes","BYTES","Bytes","bYtEs"]) {
    local r=serve(asset,{range=unit+"=10-12"})
    T.check(r.code==206 && r.body==sample.slice(10,13),unit)
}
foreach (large in ["2147483648","9999999999999999999999999999"]) {
    local end=serve(asset,{range="bytes=10-"+large})
    T.check(end.code==206 && end.body==sample.slice(10),"clamp end "+large)
    local suffix=serve(asset,{range="bytes=-"+large})
    T.check(suffix.code==206 && suffix.body==sample,"clamp suffix "+large)
    T.equal(serve(asset,{range="bytes="+large+"-"}).code,416,"unsatisfiable start")
}
foreach (bad in ["9999999999999x-","0-9999999999999x","-9999999999999x","-","2-1"]) {
    local r=serve(asset,{range="bytes="+bad})
    T.check(r.code==416 && T.field(r,"content-range")=="bytes */256",bad)
}
T.section("HTTP dates")
foreach (pair in [[0,"Thu, 01 Jan 1970 00:00:00 GMT"],
                  [784111777,"Sun, 06 Nov 1994 08:49:37 GMT"],
                  [1709244361,"Thu, 29 Feb 2024 22:06:01 GMT"],
                  [2147483648,"Tue, 19 Jan 2038 03:14:08 GMT"]]) {
    T.equal(S.httpDate(GLib.DateTime.new_from_unix_utc(pair[0])),pair[1],"epoch "+pair[0])
}
T.finish()
