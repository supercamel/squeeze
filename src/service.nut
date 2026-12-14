// Linux service commands. The listener imports no administrator scripts.
return function(S,root,args,usage) {
    local GLib=import("GLib"), Gio=import("Gio")
    local command=args[0], path="/etc/squeeze/server.nut"
    local log=function(line) {print(line+"\n");stdout.flush()}
    if (command=="version") {
        if (args.len()!=1) throw usage
        log("Squeeze "+strip(GLib.file_get_contents(root+"/../VERSION"))+
            " (SQGI "+import("system").runtime.sqgi_version+")")
        return
    }
    if (["deploy","init","sites","logs","enable","disable","restart","reload"].find(command)!=null ||
        (command=="config" && args.len()>1 && args[1]!="--dump")) {
        local child=Gio.Subprocess.new(["/usr/bin/python3","-I",root+"/admin.py"].extend(args),
            Gio.SubprocessFlags.stdin_inherit)
        child.wait(null)
        if (!child.get_successful()) throw command+" failed"
        return
    }
    if (command=="status") {
        if (args.len()!=1) throw usage
        local child=Gio.Subprocess.new(["/usr/bin/systemctl","--no-pager",command,"squeeze.service"],0)
        child.wait(null)
        if (!child.get_successful()) throw "systemctl "+command+" failed"
        return
    }
    local offset=1
    if (command=="config") {
        if (args.len()<2 || args[1]!="--dump") throw usage
        offset++
    }
    if (args.len()==offset+2 && args[offset]=="--config")
        path=GLib.canonicalize_filename(args[offset+1],null)
    else if (args.len()!=offset) throw usage
    if (!endswith(path,".nut")) throw usage
    local dir=GLib.path_get_dirname(path)
    local helper=GLib.canonicalize_filename(root+"/../build/squeeze-config",null)
    if (!GLib.file_test(helper,GLib.FileTest.is_executable))
        helper=GLib.canonicalize_filename(root+"/../../../../libexec/squeeze/squeeze-config",null)
    local evaluate=function() {
        if (!GLib.file_test(helper,GLib.FileTest.is_executable))
            throw "missing configuration evaluator, run make service or install the service package"
        if (!GLib.file_test(path,GLib.FileTest.is_regular))
            throw "missing "+path+", run squeeze init"
        local launcher=Gio.SubprocessLauncher.new(Gio.SubprocessFlags.stdout_pipe)
        launcher.set_environ(["LC_ALL=C"])
        local child=launcher.spawnv([helper,dir,GLib.path_get_basename(path)])
        launcher.close()
        return child
    }
    local file=function(value) {
        if (typeof value!="string" || !value.len() || value.len()>4096) throw "expected a file path"
        foreach (c in value) if (c<32) throw "invalid file path"
        return GLib.canonicalize_filename(value,dir)
    }
    local expand=import(root+"/profiles.nut")(S)
    local emailValid=function(value) {
        if (typeof value!="string") return false
        local at=value.find("@")
        if (!at || at>64 || value.len()>254 || value[0]==45) return false
        foreach (c in value.slice(0,at))
            if (!(c>=65 && c<=90 || c>=97 && c<=122 || c>=48 && c<=57 ||
                  c==43 || c==45 || c==46 || c==95)) return false
        local domain=value.slice(at+1)
        try {S.authority(domain)} catch (_) {return false}
        return domain.find(":")==null && !endswith(domain,".")
    }
    local resolve=function(child,output) {
        if (!child.get_successful()) throw "configuration evaluation failed, check includes and return function(server)"
        local items
        try {items=S.parseJson(output[0])} catch (_) {throw "invalid configuration data"}
        if (typeof items!="array" || items.len()>512) throw "invalid configuration data"
        local tls={certificate=file("fullchain.pem"),private_key=file("privkey.pem"),http2=true}
        local bind="0.0.0.0", port=443, redirect=null, seen=false, certificates={}, acme={}, sites=[]
        local autoEmail=null
        // Keep the same listener budget across reloads. The ordinary route
        // cap stays at 1 MiB unless a site explicitly opts into larger bodies.
        local proxy=S.ReverseProxy({bodyBytes=8388608,requestBytesPerIp=8388608})
        foreach (record in items) {
            if (typeof record!="array" || !record.len()) throw "invalid configuration record"
            if (record[0]=="https" && record.len()==3) {
                if (seen) throw "duplicate HTTPS listener"
                seen=true
                port=record[1]
                if (typeof port!="integer" || port<0 || port>65535) throw "invalid HTTPS port"
                if (typeof record[2]!="table") throw "expected HTTPS options"
                foreach (k,v in record[2]) {
                    if (k=="bind" && typeof v=="string" && Gio.InetAddress.new_from_string(v)) bind=v
                    else if (k=="certificate") tls.certificate=file(v)
                    else if (k=="privateKey") tls.private_key=file(v)
                    else if (k=="http2" && typeof v=="bool") tls.http2=v
                    else if (k=="minTls" && (v=="1.2" || v=="1.3")) tls.minTls<-v
                    else throw "invalid HTTPS option"
                }
            } else if (record[0]=="acme" && record.len()==3 && typeof record[1]=="string") {
                if (record[2]==null) {
                    if (autoEmail!=null || !emailValid(record[1])) throw "expected one ACME account email"
                    autoEmail=record[1]
                    continue
                }
                local host=record[1].tolower(), opts=record[2]
                if (host in certificates || typeof opts!="table" || opts.len()!=2 ||
                    !("dns" in opts) || ["cloudflare","rfc2136"].find(opts.dns)==null ||
                    !("email" in opts) || !emailValid(opts.email))
                    throw "expected unique ACME site, email and DNS provider"
                acme[host]<-opts
                local basePath="/etc/squeeze/tls/"+host+"/current/"
                certificates[host]<-{certificate=basePath+"fullchain.pem",private_key=basePath+"privkey.pem"}
            } else if (record[0]=="certificate" && record.len()==4 && typeof record[1]=="string") {
                local host=record[1].tolower()
                if (host in certificates) throw "duplicate certificate for site"
                certificates[host]<-{certificate=file(record[2]),private_key=file(record[3])}
            } else if (record[0]=="redirect" && record.len()==2 && redirect==null &&
                       typeof record[1]=="integer" && record[1]>0 && record[1]<=65535) {
                redirect=record[1]
            } else if (["proxy","static","application"].find(record[0])!=null &&
                       record.len()==4 && typeof record[3]=="table") {
                local options=expand(record[0],record[3])
                foreach (k,_ in options)
                    if (["profile","public","bodyBytes","handlerMs","allow","rates","security",
                         "cookies","compression","pool","webSockets","healthMs","preserveHost"].find(k)==null) throw "invalid site option"
                local kind=record[0], origin=record[2]
                if (kind=="proxy") {
                    local policy=clone options
                    local api="profile" in policy && policy.profile=="api"
                    if ("profile" in policy) delete policy.profile
                    proxy.proxy_host(record[1],origin,policy)
                    local site=proxy.bindings[record[1].tolower()].site
                    site.api=api
                    options.preserveHost<-site.preserveHost
                }
                else {
                    if ("preserveHost" in options) throw "preserveHost requires a proxy"
                    if ("healthMs" in options) throw "healthMs requires a proxy"
                    origin=file(origin)
                    if (kind=="static") {
                        if ("webSockets" in options || "pool" in options) throw "invalid static site option"
                        options.bodyBytes<-0
                    }
                    if (kind=="application" && !endswith(origin,".squeeze"))
                        throw "application needs a .squeeze manifest"
                    proxy.registerHost(record[1],options)
                }
                sites.append({kind=kind,host=record[1].tolower(),origin=origin,options=options})
            } else throw "invalid site registration"
        }
        if (!sites.len()) throw "register at least one site"
        if (autoEmail!=null) {
            if (redirect!=null && redirect!=80) throw "automatic HTTPS requires HTTP port 80"
            redirect=80
            foreach (site in sites) if (!(site.host in certificates)) {
                local basePath="/etc/squeeze/tls/"+site.host+"/current/"
                certificates[site.host]<-{certificate=basePath+"fullchain.pem",private_key=basePath+"privkey.pem"}
                acme[site.host]<-{email=autoEmail,challenge="http"}
            }
        }
        foreach (host,_ in certificates) if (!(host in proxy.bindings))
            throw "certificate for unknown site"
        foreach (host,_ in acme)
            if (host.len()>253 || host.find(".")==null || Gio.InetAddress.new_from_string(host))
                throw "ACME requires a fully qualified DNS name. Use certificate files for local tests."
        proxy.front.mapHosts(proxy.bindings,port?port:443)
        if (redirect==port) throw "HTTP and HTTPS ports must differ"
        return {bind=bind,port=port,redirect=redirect,tls=tls,acme=acme,certificates=certificates,sites=sites,front=proxy.front}
    }
    // Some GIO backends defer a mismatched key error to the first handshake.
    // Compare only the public halves during preparation, before activation.
    local publicKey=function(path,privateKey) {
        local info=Gio.File.new_for_path(path).query_info("standard::type,standard::size",0,null)
        if (info.get_file_type()!=Gio.FileType.regular || info.get_size()>1048576)
            throw "invalid TLS credential"
        local args=privateKey?["pkey","-passin","pass:","-pubout"]:["x509","-pubkey","-noout"]
        local child=Gio.Subprocess.new(["/usr/bin/openssl"].extend(args).extend(["-in",path]),
            Gio.SubprocessFlags.stdout_pipe|Gio.SubprocessFlags.stderr_silence)
        local data=child.communicate_utf8(null,null)[0]
        if (!child.get_successful() || !data) throw "invalid TLS public key"
        return data
    }
    local loadCertificate=function(front,tls,report=null) {
        local problem=function(message) {
            if (!report) throw message
            report(message)
            return null
        }
        local keys={}
        foreach (name in ["certificate","private_key"]) {
            local filename=tls[name], label=name=="certificate"?"certificate":"private key"
            if (!GLib.file_test(filename,GLib.FileTest.is_regular)) {
                problem("TLS "+label+" missing or inaccessible at "+filename+". Check the path and permissions.")
                continue
            }
            try {keys[name]<-publicKey(filename,name=="private_key")}
            catch (_) {problem("Cannot read TLS "+label+" at "+filename+". Check permissions and PEM format.")}
        }
        if (keys.len()!=2) return null
        if (keys.certificate!=keys.private_key) return problem("TLS key does not match "+tls.certificate)
        local cert
        try {cert=front.tlsConfig(tls)}
        catch (_) {return problem("Cannot load TLS chain "+tls.certificate+" or selected protocol modules")}
        local now=GLib.get_real_time()/1000000
        if (cert.pem.get_not_valid_before().to_unix()>now ||
            cert.pem.get_not_valid_after().to_unix()<=now)
            return problem("TLS certificate outside validity period at "+tls.certificate)
        return cert
    }
    local prepare=function(plan) {
        local shared=null, named={}
        foreach (site in plan.sites) {
            local cert
            if (site.host in plan.certificates) {
                local tls=clone plan.tls
                foreach (k,v in plan.certificates[site.host]) tls[k]=v
                cert=loadCertificate(plan.front,tls)
            } else {
                if (!shared) shared=loadCertificate(plan.front,plan.tls)
                cert=shared
            }
            named[site.host]<-cert
            local identity=Gio.NetworkAddress.new(site.host,plan.port)
            if (cert.pem.verify(identity,cert.pem) & Gio.TlsCertificateFlags.bad_identity)
                throw "TLS certificate does not cover "+site.host
        }
        if (!plan.certificates.len()) return shared
        local sni=import("SqFront","1.0")
        // Peek only for multiple credentials. The normal handshake timer
        // bounds fragmented ClientHello messages as well as TLS negotiation.
        return {named=named,select=async function(conn) {
            local wait=1
            while (true) {
                conn.checkTime()
                local name=sni.server_name(conn.raw.get_socket())
                if (name==null) throw "missing TLS server name"
                if (name.len()) {
                    name=name.tolower()
                    if (!(name in named)) throw "unknown TLS server name"
                    return named[name]
                }
                await sqgi.sleep(wait)
                wait=min(50,wait*2)
            }
        }}
    }
    local child=evaluate()
    local plan=resolve(child,child.communicate_utf8(null,null))
    local summary=function(snapshot) {
        local tls=clone snapshot.tls, pairs={}
        tls.private_key="[redacted]"
        foreach (name,pair in snapshot.certificates)
            pairs[name]<-{certificate=pair.certificate,private_key="[redacted]"}
        return {bind=snapshot.bind,port=snapshot.port,tls=tls,redirect=snapshot.redirect,
            acme=snapshot.acme,certificates=pairs,sites=snapshot.sites}
    }
    if (command=="config") {
        log(sqgi.json.stringify(summary(plan),2))
        return
    }
    local resources=import(root+"/site-resources.nut")(S,root)
    if (command=="doctor") return import(root+"/diagnostics.nut")(S,plan,resources,loadCertificate,log)
    local cert=prepare(plan)
    resources.inspect(plan)
    if (command=="check") {log("Configuration OK ("+plan.sites.len()+" sites)");return}
    local front=plan.front
    sqgi.timeout_add(50,resources.tick)
    local group=resources.stage(plan)
    if (group) {
        local ready=GLib.MainLoop.new(null,false), failure=null
        resources.wait(group).then(function(_) {ready.quit()},function(e) {failure=e;ready.quit()})
        ready.run()
        if (failure) {resources.close();throw failure}
    }
    local bound
    try {bound=front.bindTCP(plan.port,plan.bind,cert)}
    catch (_) {resources.close();throw "cannot listen on "+plan.bind+":"+plan.port+", check permissions and port use"}
    if (!plan.port) {
        local bindings={}
        foreach (site in plan.sites) bindings[site.host]<-front.destinations[site.host]
        front.mapHosts(bindings,bound)
    }
    front.monitor()
    local redirect=null
    local redirectHosts=function(snapshot) {
        local names=[]
        foreach (site in snapshot.sites) {
            if (plan.redirect==80) names.append(site.host)
            names.append(site.host+":"+plan.redirect)
        }
        redirect.allow_hosts(names)
    }
    if (plan.redirect) {
        local challenges=import(root+"/http-challenge.nut")(S)
        redirect=challenges.Listener({bodyBytes=1},{},{allowPublicHttp=true,csrf=false})
        redirectHosts(plan)
        redirect.use(function(req,res) {
            if (req.upgrade || req.target=="*" || req.method!="GET" && req.method!="HEAD") S.fail(405)
            if (challenges.serve(req,res)) return false
            local host=split(req.headers.host,":")[0].tolower()
            res.status(308).header("Location","https://"+host+(bound==443?"":":"+bound)+req.target)
            return false
        })
        try {redirect.listen(plan.redirect,plan.bind)}
        catch (_) {
            front.stop()
            resources.close()
            throw "cannot listen for HTTP redirects on "+plan.bind+":"+plan.redirect
        }
    }
    local managed=GLib.getenv("RUNTIME_DIRECTORY")=="/run/squeeze" && GLib.getenv("NOTIFY_SOCKET")!=null
    local publish=function(snapshot) {
        if (!managed) return
        local data={pid=Gio.Credentials.new().get_unix_pid(),config=summary(snapshot)}
        if (!GLib.file_set_contents("/run/squeeze/active.json",sqgi.json.stringify(data)+"\n"))
            throw "cannot publish active configuration"
    }
    local report=function(ok) {
        if (managed) GLib.file_set_contents("/run/squeeze/reload",ok?"ok":"failed")
    }
    local busy=false
    local reload=async function() {
        local task=evaluate()
        local output=await task.communicate_utf8_async(null,null)
        if (front.stopping) return
        local next=resolve(task,output)
        if (next.bind!=plan.bind || next.port!=plan.port || next.redirect!=plan.redirect) throw "listener changes require restart"
        local credentials=prepare(next)
        resources.inspect(next)
        local staged=resources.stage(next)
        await resources.wait(staged)
        if (front.stopping) {resources.retire(staged);return}
        if (!next.port) {
            local bindings={}
            foreach (site in next.sites) bindings[site.host]<-next.front.destinations[site.host]
            next.front.mapHosts(bindings,bound)
        }
        try {publish(next)} catch (err) {resources.retire(staged);throw err}
        if (redirect) redirectHosts(next)
        front.activate(next.front,credentials)
        local draining=group
        group=staged
        if (draining) sqgi.timeout_add(front.limits.bodyMs+front.limits.handlerMs,
            function() {resources.retire(draining);return false})
        busy=false
        report(true)
        log("Reloaded "+next.sites.len()+" sites")
    }
    GLib.unix_signal_add(0,1,function() {
        if (!busy && !front.stopping) {
            busy=true
            reload().catch(function(err) {
                busy=false
                report(false)
                log("Reload rejected, previous configuration active. "+(typeof err=="string"?err:"configuration error"))
            })
        }
        return true
    })
    foreach (sig in [2,15]) GLib.unix_signal_add(0,sig,function(){if (redirect) redirect.stop();front.stop();return true})
    if (managed) {
        publish(plan)
        local ready=Gio.Subprocess.new(["/usr/bin/systemd-notify","--ready",
            "--status=Listening on "+plan.bind+":"+bound],0)
        ready.wait(null)
        if (!ready.get_successful()) throw "cannot signal readiness"
        sqgi.timeout_add(1000,function() {
            foreach (event in front.security_events()) log(event)
            return !front.stopping
        })
        sqgi.timeout_add(5000,function() {
            local data={rates=front.rate_stats(),work=front.work_stats(),active=front.active.len(),probes=[]}
            foreach (item in front.probes) data.probes.append({site=item.name,origin=item.peer.names[0],
                healthy=item.peer.healthy})
            GLib.file_set_contents("/run/squeeze/metrics.json",sqgi.json.stringify(data)+"\n")
            return !front.stopping
        })
    }
    log("Listening on https://"+plan.bind+":"+bound)
    front.run()
    resources.close()
}
