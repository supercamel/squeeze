// Expand presets before validation so dumps and diffs show effective policy.
return function(S) {
    local presets={
        web={compression=true,pool=2},
        realtime={webSockets=true,pool=2,healthMs=10000},
        api={cookies=false,pool=2},
        uploads={bodyBytes=8388608,handlerMs=30000}
    }
    return function(kind,options) {
        local values=clone options
        if ("profile" in values) {
            local name=values.profile
            if (kind!="proxy" || typeof name!="string" || !(name in presets))
                throw "expected a proxy profile (web, realtime, api or uploads)"
            foreach (key,value in presets[name]) if (!(key in values)) values[key]<-value
            if (name=="api" && values.cookies!=false) throw "API profile requires cookies=false"
        }
        if (!("bodyBytes" in values)) values.bodyBytes<-S.defaults.bodyBytes
        if (!("public" in values)) values.public<-true
        return values
    }
}
