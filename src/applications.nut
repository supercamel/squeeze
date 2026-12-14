// One listener, one configuration and one set of SQGI processes per app.
// Capture the sibling before the caller invokes the exported initializer.
local GLib=import("GLib")
local dir=import("system").paths.get("script_dir",GLib.path_get_dirname(__FILE__))
local entry=GLib.canonicalize_filename(dir+"/application-worker.nut",null)
return function(S) {
    local Gio=import("Gio")
    local windows=GLib.DIR_SEPARATOR_S=="\\"
    local maxRecord=65536
    local checkName=function(key) {
        if (typeof key!="string" || !key.len() || key.len()>64 || !S.token(key))
            throw "invalid application name or key"
    }
    local checkFields=function(obj,keys) {
        if (typeof obj!="table") throw "expected application configuration"
        foreach (key,_ in obj) if (keys.find(key)==null) throw "unknown application option"
    }
    local checkText=function(value) {
        if (typeof value!="string" || value.len()>4096 || !S.utf8(value))
            throw "invalid application setting"
        foreach (c in value) if (!c) throw "invalid application setting"
    }
    local path=function(value) {
        checkText(value)
        if (!value.len() || !GLib.file_test(value,GLib.FileTest.is_regular))
            throw "application needs a regular file"
        return GLib.canonicalize_filename(value,null)
    }
    // Partition aggregate caps conservatively. No worker can borrow another
    // worker's share, even while the supervisor replaces a retired process.
    local totals=["connections","handlers","handshakes","webSockets","bodyReaders",
                  "producers","requestBytes","outputBytes","codecBytes"]
    S.partition <- function(limits,budget,workers) {
        if (typeof workers!="integer" || workers<1 || workers>64) throw "invalid worker budgets"
        local perWorker=S.limits(limits), result=clone limits
        checkFields(budget,totals)
        foreach (k,n in budget) {
            if (typeof n!="integer" || n<workers || n>1073741824) throw "invalid application budget"
            result[k]<-min(perWorker[k],n/workers)
        }
        return result
    }
    local digest=function(filename) {
        local stream=Gio.File.new_for_path(filename).read(null)
        local hash=GLib.Checksum.new(GLib.ChecksumType.sha256), left=268435456
        try {
            while (true) {
                local chunk=stream.read_bytes(65536,null)
                if (!chunk.get_size()) break
                left-=chunk.get_size()
                if (left<0) throw "dependency too large"
                hash.update(chunk.get_data())
            }
        } catch (_) {stream.close(null);throw "cannot verify application dependency"}
        stream.close(null)
        return hash.get_string()
    }
    S.applicationDigest <- function(filename) {return digest(path(filename))}
    // Trusted deployment pins. Verify at configuration and on every replacement.
    local verify=function(filename,expected) {
        if (typeof expected!="string" || expected.len()!=64) throw "invalid SHA-256 pin"
        foreach (c in expected)
            if ((c<48 || c>57) && (c<97 || c>102)) throw "invalid SHA-256 pin"
        if (digest(filename)!=expected) throw "application integrity mismatch"
    }
    local requireContainer=function() {
        if (!import("SqWin","1.0").is_app_container())
            throw "production requires a Windows AppContainer"
    }
    local record=function(spec,workers) {
        if (!("script" in spec)) throw "missing application script"
        local out={script=path(spec.script),settings={},files={},tls=null,limits={},
                   production=true,pins={},secrets={},upstreams={}}
        if ("production" in spec) {
            if (typeof spec.production!="bool") throw "invalid production option"
            out.production=spec.production
        }
        if (out.production && !("sha256" in spec)) throw "production requires a script pin"
        if (out.production && windows) requireContainer()
        if ("sha256" in spec) out.pins[out.script]<-spec.sha256
        if ("dependencies" in spec) {
            if (typeof spec.dependencies!="table" || spec.dependencies.len()>32)
                throw "invalid dependencies"
            foreach (name,digest in spec.dependencies) {
                local file=path(name)
                if (file in out.pins || file==out.script) throw "duplicate dependency"
                out.pins[file]<-digest
            }
        }
        foreach (name,digest in out.pins) verify(name,digest)
        local budget={}
        if (out.production) foreach (k in totals) budget[k]<-S.defaults[k]
        if ("budget" in spec) {
            checkFields(spec.budget,totals)
            foreach (k,v in spec.budget) budget[k]<-v
        }
        out.limits=S.partition("limits" in spec?spec.limits:{},budget,workers)
        local cap=S.limits(out.limits).responseBytes
        if ("secrets" in spec) {
            if (typeof spec.secrets!="table" || spec.secrets.len()>16) throw "invalid application secrets"
            foreach (name,filename in spec.secrets) {
                checkName(name)
                out.secrets[name]<-path(filename)
            }
        }
        if ("upstreams" in spec) {
            if (typeof spec.upstreams!="table" || spec.upstreams.len()>4) throw "invalid upstreams"
            foreach (name,item in spec.upstreams) {
                checkName(name)
                checkFields(item,["host","port"])
                if (!("host" in item) || !("port" in item) || typeof item.port!="integer" ||
                    item.port<1 || item.port>65535 || (item.host!="127.0.0.1" && item.host!="::1"))
                    throw "expected fixed loopback upstream"
                if (windows) throw "restricted upstreams require Linux"
                out.upstreams[name]<-{host=item.host,port=item.port}
            }
        }
        if ("settings" in spec) {
            if (typeof spec.settings!="table" || spec.settings.len()>64) throw "invalid application settings"
            foreach (key,value in spec.settings) {
                checkName(key)
                checkText(value)
                out.settings[key]<-value
            }
        }
        if ("files" in spec) {
            if (typeof spec.files!="table" || spec.files.len()>64) throw "invalid application files"
            foreach (key,item in spec.files) {
                checkName(key)
                checkFields(item,["path","maxBytes","stream"])
                local stream="stream" in item?item.stream:false
                if (typeof stream!="bool") throw "invalid file mode"
                if (!("path" in item) || !("maxBytes" in item) || typeof item.maxBytes!="integer" ||
                    item.maxBytes<1 || item.maxBytes>(stream?1073741824:cap)) throw "invalid application file limit"
                out.files[key]<-{path=path(item.path),maxBytes=item.maxBytes,stream=stream}
            }
        }
        if ("tls" in spec) {
            local tls=spec.tls
            checkFields(tls,["certificate","private_key","minTls","http2"])
            if (!("certificate" in tls) || !("private_key" in tls) ||
                ("minTls" in tls && tls.minTls!="1.2" && tls.minTls!="1.3") ||
                ("http2" in tls && typeof tls.http2!="bool")) throw "invalid application TLS configuration"
            out.tls=clone tls
            out.tls.certificate=path(tls.certificate)
            out.tls.private_key=path(tls.private_key)
        }
        // Serialize once, before binding. Replacements receive the same
        // snapshot even if the caller later edits a nested settings table.
        local body=sqgi.json.stringify(out)
        if (body.len()>maxRecord) throw "application configuration too large"
        return GLib.Bytes.new(format("%08d",body.len())+body)
    }
    local receive=function(input,count) {
        local pieces=[]
        while (count) {
            local data=input.read_bytes(count,null)
            if (!data.get_size()) throw "incomplete application configuration"
            pieces.append(data.get_data())
            count-=data.get_size()
        }
        return S.concat(pieces)
    }
    // Compact entry points receive a strict loopback app. The full three-
    // argument form retains explicit host and resource configuration.
    S.registerApplication <- function(register,app,settings,files) {
        if (typeof register!="function") throw "expected application registration function"
        local info=register.getinfos()
        local compact=!info.native && !info.varargs && info.parameters.len()==2
        local result=compact?register(app.allow_loopback()):register(app,settings,files)
        if (result!=null && result!=app) throw "expected synchronous application setup"
    }
    S.workerSetup <- function(input) {
        local size=0
        foreach (c in receive(input,8)) {
            if (c<48 || c>57) throw "invalid application configuration"
            size=size*10+c-48
        }
        if (size<1 || size>maxRecord) throw "invalid application configuration"
        local cfg=S.parseJson(receive(input,size))
        // Check independently in the child before loading application code or data.
        if (windows && cfg.production) requireContainer()
        foreach (name,digest in cfg.pins) verify(name,digest)
        local app=cfg.production?S.Server(cfg.limits):S.StandaloneServer(cfg.limits), files={}
        app.secrets={}
        foreach (name,file in cfg.secrets) app.secrets[name]<-S.readSecret(file)
        app.upstreams={}
        foreach (name,item in cfg.upstreams) {
            local client=Gio.SocketClient.new()
            client.set_enable_proxy(false)
            client.set_timeout(1)
            local host=item.host=="::1"?"[::1]":item.host
            app.upstreams[name]<-client.connect_to_host(host,item.port,null)
        }
        foreach (key,item in cfg.files) files[key]<-item.stream?
            app.open_download(item.path,item.maxBytes):app.open_file(item.path,item.maxBytes)
        // Only this application's trusted module runs in this VM. It must
        // return a synchronous registration function. Invoke it after the
        // process restrictions are installed.
        local register=import(cfg.script)
        if (typeof register!="function") throw "expected application registration function"
        return {app=app,register=register,settings=cfg.settings,files=files,tls=cfg.tls,
                pinned=cfg.script in cfg.pins,production=cfg.production}
    }
    S.Applications <- class {
        pools=null
        running=false
        stopping=false
        slots=0
        constructor() {
            if (S.isWorker()) throw "workers cannot supervise applications"
            pools={}
        }
        function add(name,spec) {
            if (running || stopping) throw "application setup is closed"
            checkName(name)
            if (name in pools) throw "duplicate application"
            checkFields(spec,["script","settings","files","pool","port","host","tls","limits",
                              "budget","production","sha256","dependencies","secrets","upstreams"])
            local opts="pool" in spec?spec.pool:{}
            if (typeof opts!="table" || "workerEnv" in opts || "linuxSandbox" in opts)
                throw "application pools have fixed environment and sandbox policies"
            opts=clone opts
            if (!windows) opts.linuxSandbox<-"preloaded"
            local ip="host" in spec?spec.host:"127.0.0.1"
            checkText(ip)
            local addr=Gio.InetAddress.new_from_string(ip)
            if (!addr || addr.get_is_any()) throw "use a concrete application address"
            if (!addr.get_is_loopback() && !("tls" in spec)) throw "public applications require TLS"
            local port="port" in spec?spec.port:0
            if (typeof port!="integer" || port<0 || port>65535) throw "invalid listener"
            local config=record(spec,"workers" in opts?opts.workers:S.defaultWorkers)
            local pool=S.Supervisor(entry,opts)
            if (slots+pool.options.workers>64) throw "too many application workers"
            pool.startup=config
            port=pool.listen(port,ip)
            pools[name]<-pool
            slots+=pool.options.workers
            return port
        }
        function ready() {
            if (stopping || !pools.len()) return false
            foreach (_,pool in pools) if (!pool.ready()) return false
            return true
        }
        function status(name) {
            if (!(name in pools)) throw "unknown application"
            local pool=pools[name]
            return {ready=pool.ready(),workers=pool.slots.len(),restarts=pool.restarts,
                    quarantined=pool.quarantined()}
        }
        function stop() {
            if (stopping) return
            stopping=true
            foreach (_,pool in pools) {
                pool.stop()
                if (!running) pool.close()
            }
        }
        function run() {
            if (running || stopping || !pools.len()) throw "no runnable applications"
            running=true
            S.runPools(this,pools)
            running=false
            stopping=true
        }
    }
}
