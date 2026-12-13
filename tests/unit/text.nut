// Construct UTF-8 by code point. The validator reads the encoding in the opposite
// direction. Surrogates are deliberately encoded here and must be rejected.
local GLib=import("GLib")
local T=import(GLib.path_get_dirname(__FILE__)+"/checks.nut"), S=T.S
local byte=[]
for (local i=0;i<256;++i) byte.append(format("%c",i))
local encode=function(n) {
    if (n<128) return byte[n]
    local tail=byte[128+(n%64)]
    n=n/64
    if (n<32) return byte[192+n]+tail
    tail=byte[128+(n%64)]+tail
    n=n/64
    if (n<16) return byte[224+n]+tail
    return byte[240+n/64]+byte[128+(n%64)]+tail
}
T.section("every Unicode code point, including surrogate exclusions")
for (local n=0;n<=0x10ffff;++n) {
    local scalar=n<0xd800 || n>=0xe000
    T.check(S.utf8(encode(n))==scalar,n)
}
T.section("all one- and two-byte strings")
for (local a=0;a<256;++a) {
    T.equal(S.utf8(byte[a]),a<128,a)
    for (local b=0;b<256;++b) {
        local legal=(a<128 && b<128) || (a>=194 && a<=223 && b>=128 && b<192)
        T.check(S.utf8(byte[a]+byte[b])==legal,256*a+b)
    }
}
T.section("truncated and interrupted multi-byte sequences")
foreach (point in [128,2047,2048,0xd7ff,0xe000,0xffff,0x10000,0x40000,0x10ffff]) {
    local s=encode(point)
    for (local i=1;i<s.len();++i) {
        local prefix=s.slice(0,i)
        T.check(!S.utf8(prefix),"truncated "+point+"/"+i)
        foreach (c in byte) {
            if (c[0]>=128 && c[0]<=191) continue
            T.check(!S.utf8("ok"+prefix+c+s.slice(i+1)+"ok"),
                    format("U+%x offset %d byte %02x",point,i,c[0]))
        }
    }
}
foreach (n in [0x110000,0x13ffff,0x140000,0x1fffff])
    T.check(!S.utf8(encode(n)),n)
foreach (length in [2,3,4]) {
    local lead=length==2?192:length==3?224:240
    local tail=T.repeat(byte[128],length-2)
    for (local b=128;b<=191;++b)
        T.check(S.utf8(byte[lead]+byte[b]+tail)==(length==3?b>=160:length==4?b>=144:false),
                format("minimum sequence %d second byte %02x",length,b))
}
T.section("frame payload preservation and canonical length encoding")
local sample=S.concat(byte)
local block=T.repeat(sample,257)
local lengths=[65534,65535,65536,65537,65792]
for (local n=0;n<=260;++n) lengths.append(n)
foreach (n in lengths) foreach (op in [1,2,8,9,10]) {
    if (op>=8 && n>125) continue
    local payload=block.slice(0,n), frame=S.frame(op,payload)
    local header=n<126?2:n<65536?4:10
    local length=header==2?frame[1]:0
    for (local i=2;i<header;++i) length=length*256+frame[i]
    T.check(frame[0]==128+op && frame[1]==(n<126?n:n<65536?126:127) &&
            length==n && frame.slice(header)==payload,"op="+op+" length="+n)
}
T.finish()
