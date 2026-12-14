// The parent owns the listener. Workers share it, report heartbeats on
// stdout and drain on stdin EOF. Load native helpers only for a worker pool.
return function(S) {
    local Gio=import("Gio"), GLib=import("GLib")
    local windows=GLib.DIR_SEPARATOR_S=="\\"
    local wouldBlock=function(err) {
        return err instanceof sqgi.GError && err.domain==GLib.quark_to_string(Gio.io_error_quark()) &&
               err.code==Gio.IOErrorEnum.would_block
    }
    local now=@() GLib.get_monotonic_time()/1000
    // The base SocketAddress type in the typelib does not expose the
    // Internet-specific address and port. Only IPv4/IPv6 TCP listeners enter.
    local inetBound=function(sock) {
        local family=sock.get_family()
        if (family!=Gio.SocketFamily.ipv4 && family!=Gio.SocketFamily.ipv6)
            throw "expected internet socket"
        return sock.get_local_address()
    }
    // The accept source and its retry timer are mutually exclusive. Stopping a
    // worker must cancel whichever source currently owns the listener.
    S.WorkerListener <- class {
        socket=null
        app=null
        config=null
        allowed=null
        watch=null
        delay=50
        empty=false
        constructor(owner,listener,tls,hosts) {
            app=owner
            socket=listener
            config=tls
            allowed=hosts
        }
        function start() {
            if (app.stopping || watch!=null) return
            local owner=this
            // Duplicated Winsock sockets share a single event registration.
            // Avoid overwriting a sibling's registration. Drain a bounded
            // batch per timer tick, then yield to established connections.
            if (windows) watch=sqgi.timeout_add(10,function() {
                for (local i=0;i<16;++i) {
                    if (!owner.incoming()) return false
                    if (owner.empty) break
                }
                return true
            })
            else watch=GLib.unix_fd_add_full(0,socket.get_fd(),GLib.IOCondition.in,
                function(...) {return owner.incoming()})
        }
        function incoming() {
            local peer
            empty=false
            try {peer=socket.accept(null)}
            catch (e) {
                // Nonblocking accept after a sibling won the race is normal.
                if (wouldBlock(e)) {empty=true;return true}
                app.audit.record("tcp",503)
                local owner=this
                watch=sqgi.timeout_add(delay,function() {
                    owner.watch=null
                    owner.start()
                    return false
                })
                delay=delay>=500?1000:delay*2
                return false
            }
            delay=50
            if (peer) app.accept(peer.connection_factory_create_connection(),config,allowed)
            return true
        }
        function stop() {
            if (watch!=null) sqgi.source_remove(watch)
            watch=null
            socket.close()
        }
    }
    // Irreversible. Call only after bootstrapping the process and before
    // dispatching any untrusted requests.
    local checkSandbox=function(mode) {
        if (mode!="read-only" && mode!="preloaded") throw "invalid Linux sandbox mode"
    }
    S.lockdown <- function(mode="read-only") {
        checkSandbox(mode)
        if (windows) throw "the syscall sandbox requires Linux"
        if (!import("SqGuard","1.0").lockdown(mode=="read-only")) throw "worker sandbox failed"
    }
    S.isWorker <- @() GLib.getenv("SQUEEZE_WORKER")=="1"
    S.worker <- function(app,tls=null) {
        if (!S.isWorker()) throw "worker requires a supervisor"
        if (tls && "http3" in tls && tls.http3) throw "worker pool requires TCP"
        local socket, input, out
        if (windows) {
            local win=import("SqWin","1.0")
            input=win.control()
            socket=win.receive(input)
        } else {
            socket=Gio.Socket.new_from_fd(3)
            input=Gio.UnixInputStream.new(0,false)
            out=Gio.UnixOutputStream.new(1,false)
        }
        local policy=GLib.getenv("SQUEEZE_LINUX_SANDBOX")
        local setup=null
        if (app==null) {
            if (!windows && policy!="preloaded") throw "missing application sandbox"
            setup=S.workerSetup(input)
            app=setup.app
            tls=setup.tls
        }
        local bound=inetBound(socket)
        local config=tls==null?null:app.tlsConfig(tls)
        // Register the signal callbacks before lockdown so libffi can
        // prepare its closure pool under systemd MemoryDenyWriteExecute.
        if (!windows) foreach (sig in [2,15])
            GLib.unix_signal_add(0,sig,function(){app.stop();return true})
        if (setup) {
            if (policy!=null) S.lockdown(policy)
            // Windows receive() installed a one-process job and workerSetup
            // verified the AppContainer. Linux installed the preloaded filter.
            app.managed=setup.production && setup.pinned && (windows || policy=="preloaded")
            S.registerApplication(setup.register,app,setup.settings,setup.files)
            app.secrets=null
            setup=null
            policy=null
        }
        app.checkListener(bound.get_address(),tls!=null)
        // All workers can wake for one arrival. A sibling may already have
        // accepted it, so never wait for a second arrival in this callback.
        socket.set_blocking(false)
        local allowed=app.listenerHosts(bound.get_address(),bound.get_port(),config!=null)
        local listener=S.WorkerListener(app,socket,config,allowed)
        listener.start()
        app.services.append({worker=listener})
        local beat=function() {
            if (app.stopping) return false
            try {
                if (windows) {print(".");stdout.flush()}
                else out.write_bytes(GLib.Bytes.new("."),null)
            }
            catch (_) {app.stop();return false}
            return true
        }
        input.read_bytes_async(1,0).then(function(_) {app.stop()},function(_) {app.stop()})
        if (policy!=null) S.lockdown(policy)
        if (beat()) sqgi.timeout_add(200,beat)
        app.run()
    }
    // prlimit with no target reports its own inherited limits. Request
    // explicit machine-readable columns and keep locale changes in the child.
    local inheritedLimits=function(program) {
        local probe=Gio.SubprocessLauncher.new(Gio.SubprocessFlags.stdout_pipe)
        probe.set_environ(["LC_ALL=C"])
        local child=probe.spawnv([program,"--raw","--noheadings","--output=RESOURCE,SOFT",
                                  "--cpu","--as","--nofile"])
        probe.close()
        local output=child.communicate_utf8(null,null)[0]
        if (!child.get_successful()) throw "cannot query inherited worker limits"
        if (!output || !strip(output).len()) throw "empty prlimit output"
        local values={}
        foreach (line in split(strip(output),"\n")) {
            local fields=split(line," ")
            if (fields.len()!=2 || fields[0] in values) throw "unexpected prlimit output"
            values[fields[0]]<-fields[1]
        }
        return values
    }
    local capped=function(values,name,requested) {
        if (!(name in values)) throw "missing inherited limit: "+name
        local value=values[name]
        if (value=="unlimited") return requested
        if (!value.len()) throw "empty inherited limit: "+name
        local n=0
        foreach (digit in value) {
            if (digit<48 || digit>57) throw "invalid inherited resource limit"
            if (n<requested) n=n*10+digit-48
        }
        return n<requested?n:requested
    }
    // Replace the inherited environment, including on replacement. Keep
    // module discovery and the selected TLS backend, never the whole shell.
    local workerEnvironment=function(settings,sandbox) {
        local env=["SQUEEZE_WORKER=1"]
        if (sandbox) {
            env.append("SQUEEZE_LINUX_SANDBOX="+sandbox)
        }
        if (sandbox || windows) env.append("SQGI_JIT=0")
        if (windows) {
            foreach (key in ["SystemRoot","WINDIR","TEMP","TMP"]) {
                local value=GLib.getenv(key)
                if (value) env.append(key+"="+value)
            }
        } else {
            env.extend(["PATH=/usr/bin:/bin","MALLOC_ARENA_MAX=2","LC_ALL=C.UTF-8"])
        }
        foreach (key in ["GIO_USE_TLS","SQUEEZE_TLS","SQGI_APP_SHARE"]) {
            local value=GLib.getenv(key)
            if (value) env.append(key+"="+value)
        }
        local sep=GLib.SEARCHPATH_SEPARATOR_S
        foreach (key in ["GI_TYPELIB_PATH","GIO_MODULE_DIR","GIO_EXTRA_MODULES",
                          windows?"PATH":"LD_LIBRARY_PATH"]) {
            local value=GLib.getenv(key)
            if (!value || !value.len()) continue
            local paths=[]
            foreach (path in split(value,sep))
                if (path.len() && GLib.path_is_absolute(path)) paths.append(path)
            if (paths.len()) env.append(key+"="+GLib.strjoinv(sep,paths))
        }
        foreach (name,value in settings) env.append(name+"="+value)
        return env
    }
    local defaults={workers=2,memoryMiB=1024,cpuSeconds=600,openFiles=1024,watchdogMs=5000,
                    graceMs=12000,recycleMs=3600000,backoffMs=250,
                    quarantineAfter=5,quarantineMs=60000}
    S.defaultWorkers <- defaults.workers
    S.Supervisor <- class {
        options=null
        launcher=null
        socket=null
        slots=null
        startup=null
        stopping=false
        runner=null
        privilege=null
        environment=null
        win=null
        limit=null
        entry=null
        restarts=0
        constructor(script,opts={}) {
            if (typeof opts!="table" || typeof script!="string" || !script.len() ||
                !GLib.file_test(script,GLib.FileTest.is_regular)) throw "invalid worker script"
            options=clone defaults
            local settings={}
            options.linuxSandbox<-null
            foreach (k,v in opts) {
                if (k=="workerEnv") {
                    if (typeof v!="table" || v.len()>64) throw "invalid worker environment"
                    foreach (name,value in v) {
                        if (typeof name!="string" || name.len()<5 || name.len()>128 ||
                            !startswith(name,"APP_") || typeof value!="string" || value.len()>4096)
                            throw "invalid worker environment"
                        foreach (c in name)
                            if (c!=95 && (c<65 || c>90) && (c<48 || c>57))
                                throw "invalid worker environment"
                        foreach (c in value) if (!c) throw "invalid worker environment"
                        settings[name]<-value
                    }
                    continue
                }
                if (k=="linuxSandbox") {
                    checkSandbox(v)
                    options.linuxSandbox=v
                    continue
                }
                if (!(k in defaults) || typeof v!="integer" || v<1 || v>1073741824)
                    throw "invalid worker option"
                options[k]=v
            }
            if (options.workers>64 || options.openFiles<=4 || options.memoryMiB/options.workers<512 ||
                options.cpuSeconds<options.workers || options.watchdogMs<600 ||
                options.recycleMs<options.watchdogMs || options.backoffMs>30000 ||
                options.quarantineAfter>1000 || options.quarantineMs<1000)
                throw "invalid worker budgets"
            environment=workerEnvironment(settings,options.linuxSandbox)
            local paths=import("system").paths
            runner="executable" in paths?paths.executable:GLib.find_program_in_path("sqgi")
            if (!runner) throw "worker supervisor needs a standalone SQGI interpreter"
            runner=GLib.canonicalize_filename(runner,null)
            if (windows) {
                if (options.linuxSandbox) throw "the syscall sandbox requires Linux"
                if ("openFiles" in opts) throw "openFiles requires Linux"
                options.openFiles=null
                win=import("SqWin","1.0")
            } else {
                if (Gio.Credentials.new().get_unix_user()==0) throw "run workers under an unprivileged account"
                privilege=GLib.find_program_in_path("setpriv")
                limit=GLib.find_program_in_path("prlimit")
                if (!limit || !privilege) throw "Linux worker supervisor needs util-linux prlimit and setpriv"
                privilege=GLib.canonicalize_filename(privilege,null)
                limit=GLib.canonicalize_filename(limit,null)
                if (options.linuxSandbox) import("SqGuard","1.0")
            }
            entry=GLib.canonicalize_filename(script,null)
            command() // Validate host limit support before opening a listener.
            slots=[]
            for (local i=0;i<options.workers;++i)
                slots.append({child=null,started=0,beat=0,until=0,next=0,
                              failures=0,quarantine=0,delay=options.backoffMs,planned=false})
        }
        function command() {
            if (win) return [runner,entry]
            local limits=inheritedLimits(limit)
            local files=capped(limits,"NOFILE",options.openFiles)
            local memory=capped(limits,"AS",options.memoryMiB/options.workers*1048576)
            local cpu=capped(limits,"CPU",options.cpuSeconds/options.workers)
            // stdin, stdout, stderr and the inherited socket already use 0..3.
            if (files<=4) throw "worker needs a descriptor beyond the listener"
            return [privilege,"--no-new-privs","--inh-caps=-all","--ambient-caps=-all","--",
                    limit,"--as="+memory,"--cpu="+cpu,"--nofile="+files,"--core=0","--",runner,entry]
        }
        function listen(port,host="127.0.0.1") {
            if (socket || stopping || typeof port!="integer" || port<0 || port>65535)
                throw "invalid listener"
            local ip=Gio.InetAddress.new_from_string(host)
            if (!ip || ip.get_is_any()) throw "use a concrete worker address"
            local sock=Gio.Socket.new(ip.get_family(),Gio.SocketType.stream,Gio.SocketProtocol.tcp)
            sock.set_blocking(false)
            sock.bind(Gio.InetSocketAddress.new(ip,port),!windows)
            sock.listen()
            local flags=Gio.SubprocessFlags.stdin_pipe|Gio.SubprocessFlags.stdout_pipe
            // SQGI exception dumps can include local variables. Keep per-app
            // diagnostics out of a shared supervisor error stream.
            // Use a separate pipe on Windows so a contained worker does
            // not need to open a null device. Never merge it with heartbeats.
            if (startup) flags=flags|(win?Gio.SubprocessFlags.stderr_pipe:Gio.SubprocessFlags.stderr_silence)
            launcher=Gio.SubprocessLauncher.new(flags)
            launcher.set_environ(environment)
            if (!win) {
                local fds=Gio.UnixFDList.new()
                fds.append(sock.get_fd())
                launcher.take_fd(fds.get(0),3)
            }
            socket=sock
            return inetBound(sock).get_port()
        }
        async function discardErrors(pipe) {
            while (true) {
                local bytes=await pipe.read_bytes_async(4096,0)
                if (!bytes.get_size()) return
            }
        }
        async function monitor(slot,child) {
            if (win) {
                local pid=child.get_identifier()
                if (!pid) throw "worker exited before socket transfer"
                local packet=win.duplicate(socket,pid.tointeger(),options.memoryMiB/options.workers,
                                          options.cpuSeconds/options.workers)
                local written=await child.get_stdin_pipe().write_bytes_async(packet,0)
                if (written!=packet.get_size()) throw "incomplete socket transfer"
            }
            if (startup) {
                local offset=0, size=startup.get_size()
                while (offset<size) {
                    local part=offset?GLib.Bytes.new(startup.get_data().slice(offset)):startup
                    local n=await child.get_stdin_pipe().write_bytes_async(part,0)
                    if (n<=0) throw "incomplete application configuration"
                    offset+=n
                }
            }
            local pipe=child.get_stdout_pipe()
            while (slot.child==child) {
                local data=await pipe.read_bytes_async(256,0)
                if (!data.get_size()) return
                if (slot.child==child && data.get_data().find(".")!=null) slot.beat=now()
            }
        }
        function retry(slot,t) {
            ++restarts
            slot.next=t+slot.delay
            slot.delay=slot.delay>=15000?30000:slot.delay*2
            if (++slot.failures>=options.quarantineAfter) {
                slot.quarantine=max(slot.next,t+options.quarantineMs)
                slot.next=slot.quarantine
                slot.failures=0
                slot.delay=options.backoffMs
            }
        }
        function quarantined() {
            local count=0, t=now()
            foreach (slot in slots) if (slot.quarantine>t) ++count
            return count
        }
        function start(slot,t,argv) {
            local child
            try {child=launcher.spawnv(argv)}
            catch (_) {retry(slot,t);return}
            slot.started=t
            slot.beat=t
            slot.until=0
            slot.planned=false
            slot.child=child
            local owner=this
            local failed=function(_) {if (slot.child==child) child.force_exit()}
            if (win && startup) discardErrors(child.get_stderr_pipe()).catch(failed)
            monitor(slot,child).catch(failed)
            child.wait_async().then(function(_) {
                slot.child=null
                if (slot.planned) slot.next=0
                else owner.retry(slot,now())
            },function(_) {child.force_exit();owner.stop();slot.child=null})
        }
        function retire(slot,t) {
            slot.until=t+options.graceMs
            slot.planned=true
            try {slot.child.get_stdin_pipe().close(null)} catch (_) {slot.child.force_exit()}
        }
        function ready() {
            foreach (slot in slots)
                if (!slot.child || slot.until || slot.beat==slot.started) return false
            return !stopping
        }
        function tick() {
            local t=now(), live=0, recycle=ready(), argv=null
            foreach (slot in slots) {
                if (!slot.child) {
                    if (!stopping && t>=slot.next) {
                        // A batch of simultaneous starts shares a single query.
                        if (argv==null) {
                            try {argv=command()} catch (_) {argv=false}
                        }
                        if (argv) start(slot,now(),argv)
                        else retry(slot,t)
                    }
                    continue
                }
                ++live
                if (slot.until) {
                    if (t>=slot.until) slot.child.force_exit()
                } else if (stopping) retire(slot,t)
                else if (t-slot.beat>=options.watchdogMs) slot.child.force_exit()
                else if (recycle && t-slot.started>=options.recycleMs) {
                    retire(slot,t)
                    recycle=false
                } else if (t-slot.started>=30000 && slot.beat!=slot.started) {
                    slot.delay=options.backoffMs
                    slot.failures=0
                }
            }
            return !stopping || live>0
        }
        function stop() {stopping=true}
        function close() {
            if (launcher && !win) launcher.close()
            if (socket) socket.close()
            launcher=null
            socket=null
            startup=null
        }
        function run() {
            if (!socket || stopping) throw "supervisor is not listening"
            S.runPools(this,[this])
        }
    }
    // A single main loop drives all pools. Each child and watchdog still
    // belongs to exactly one pool, including during replacement and drain.
    S.runPools <- function(owner,pools) {
        local loop=GLib.MainLoop.new(null,false), signals=[]
        if (!windows) foreach (sig in [2,15])
            signals.append(GLib.unix_signal_add(0,sig,function(){owner.stop();return true}))
        local tick=function() {
            local live=false
            foreach (_,pool in pools) if (pool.tick()) live=true
            if (!live) loop.quit()
            return live
        }
        if (tick()) {
            sqgi.timeout_add(50,tick)
            loop.run()
        }
        foreach (id in signals) sqgi.source_remove(id)
        foreach (_,pool in pools) pool.close()
    }
}
