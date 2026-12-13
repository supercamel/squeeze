// Only bounded scalar tokens reach the native JSON decoder. Containers are
// built here so duplicate keys can be rejected before a table overwrites them.
return function(S) {
    local defaults={depth=32,properties=256,elements=4096,stringBytes=65536,
                    numberBytes=64,nodes=16384,budgetBytes=4194304}
    S.jsonLimits <- function(opts) {
        if (typeof opts!="table") throw "invalid JSON limits"
        local out=clone defaults
        foreach (k,v in opts) {
            if (!(k in defaults) || typeof v!="integer" || v<1 || v>defaults[k])
                throw "invalid JSON limit"
            out[k]=v
        }
        return out
    }
    local Parser=class {
        text=null
        lim=null
        pos=0
        end=0
        left=0
        nodes=0
        constructor(input,limits) {
            text=input
            lim=limits
            end=text.len()
            left=lim.budgetBytes
            charge(end)
            if (!S.utf8(text)) S.fail()
        }
        function charge(n) {
            if (n>left) S.fail(413)
            left-=n
        }
        function peek() {return pos<end?text[pos]:-1}
        function space() {
            while (pos<end) {
                local c=text[pos]
                if (c!=32 && c!=9 && c!=10 && c!=13) return
                ++pos
            }
        }
        function scalar(start) {
            try {return sqgi.json.parse(text.slice(start,pos))}
            catch (_) {S.fail()}
        }
        function quoted() {
            local start=pos
            if (peek()!=34) S.fail()
            ++pos
            while (pos<end) {
                local c=text[pos++]
                if (c==34) {
                    local n=pos-start-2
                    if (n>lim.stringBytes) S.fail(413)
                    charge(64+n*2)
                    return scalar(start)
                }
                if (c<32) S.fail()
                if (c==92) ++pos
                if (pos-start-1>lim.stringBytes) S.fail(413)
            }
            S.fail()
        }
        function value(depth) {
            if (++nodes>lim.nodes) S.fail(413)
            charge(128)
            space()
            local c=peek()
            if (c==34) return quoted()
            if (c==123 || c==91) {
                if (depth>=lim.depth) S.fail(413)
                local object=c==123, close=object?125:93, result=object?{}:[], count=0
                ++pos
                space()
                if (peek()==close) {++pos;return result}
                while (true) {
                    if (++count>(object?lim.properties:lim.elements)) S.fail(413)
                    if (object) {
                        space()
                        local key=quoted()
                        if (key in result) S.fail()
                        space()
                        if (peek()!=58) S.fail()
                        ++pos
                        result[key]<-value(depth+1)
                    } else result.append(value(depth+1))
                    space()
                    if (peek()==close) {++pos;return result}
                    if (peek()!=44) S.fail()
                    ++pos
                }
            }
            if (c==116 || c==102 || c==110) {
                local word=c==116?"true":c==102?"false":"null"
                if (pos+word.len()>end || text.slice(pos,pos+word.len())!=word) S.fail()
                pos+=word.len()
                return c==110?null:c==116
            }
            if (c!=45 && (c<48 || c>57)) S.fail()
            local start=pos, integral=true
            while (pos<end) {
                c=text[pos]
                if (c==46 || c==101 || c==69) integral=false
                else if (c!=45 && c!=43 && (c<48 || c>57)) break
                if (++pos-start>lim.numberBytes) S.fail(413)
            }
            local n=scalar(start)
            if (typeof n=="float" && (integral || n-n!=0.0)) S.fail()
            return n
        }
        function parse() {
            local result=value(0)
            space()
            if (pos!=end) S.fail()
            return result
        }
    }
    S.parseJson <- function(data,opts={}) {
        return Parser(data,S.jsonLimits(opts)).parse()
    }
}
