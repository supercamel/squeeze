// QUIC v1 endpoint. The GLib loop owns the UDP socket and drives step().
#include "codec.hpp"
#include <quiche.h>
#include <gio/gnetworking.h>
#ifdef _WIN32
#include <bcrypt.h>
#else
#include <sys/random.h>
#endif

namespace {
using Byte=uint8_t;
const Byte *bytes(const std::string &s) {return reinterpret_cast<const Byte*>(s.data());}
std::string binary(const Byte *p,size_t n) {return {reinterpret_cast<const char*>(p),n};}
bool retry_random(Byte (&out)[48]) {
#ifdef _WIN32
    return BCryptGenRandom(nullptr,out,sizeof out,BCRYPT_USE_SYSTEM_PREFERRED_RNG)==0;
#else
    return getrandom(out,sizeof out,GRND_NONBLOCK)==sizeof out;
#endif
}
struct Address {
    std::shared_ptr<GSocketAddress> gio;
    sockaddr_storage data{};
    socklen_t size=sizeof data;
    sockaddr *ptr() {return reinterpret_cast<sockaddr*>(&data);}
    // Take ownership of the GIO address. Only quiche needs a native copy.
    bool take(GSocketAddress *addr) {
        if (!addr) return false;
        gio.reset(addr,g_object_unref);
        const auto n=g_socket_address_get_native_size(addr);
        if (!G_IS_INET_SOCKET_ADDRESS(addr) || n<=0 || size_t(n)>sizeof data) return false;
        size=static_cast<socklen_t>(n);
        return g_socket_address_to_native(addr,&data,sizeof data,nullptr);
    }
    std::string ip() const {
        auto *addr=g_inet_socket_address_get_address(G_INET_SOCKET_ADDRESS(gio.get()));
        g_autofree char *text=g_inet_address_to_string(addr);
        return text?text:"";
    }
    void send(GSocket *socket,const Byte *packet,gsize len) const {
        g_socket_send_to(socket,gio.get(),reinterpret_cast<const gchar*>(packet),len,nullptr,nullptr);
    }
    bool operator==(const Address& other) const {
        return size==other.size && !memcmp(&data,&other.data,size);
    }
};
struct Challenge {
    Address remote;
    std::string cid,original;
    gint64 expires;
};
struct Peer {
    Address remote;
    std::string ip;
    quiche_conn *quic=nullptr;
    quiche_h3_conn *h3=nullptr;
    std::map<uint64_t,int64_t> streams;
    bool negotiating=true;
    gint64 started=g_get_monotonic_time();
    ~Peer() {
        if (h3) quiche_h3_conn_free(h3);
        if (quic) quiche_conn_free(quic);
    }
    void close() {
        quiche_conn_close(quic,true,0x10e,reinterpret_cast<const Byte*>(""),0);
    }
};
struct Endpoint final : Codec {
    GSocket *socket;
    Address local;
    unsigned maxPeers;
    gint64 lifetime;
    quiche_config *config=nullptr;
    quiche_h3_config *settings=nullptr;
    std::map<std::string,Challenge> challenges;
    std::map<std::string,Peer> peers;
    int64_t serial=0;

    Endpoint(Limits l,GSocket *s,unsigned n,unsigned ms):
        Codec(l),socket(G_SOCKET(g_object_ref(s))),maxPeers(n),lifetime(1000LL*ms) {}
    ~Endpoint() override {
        peers.clear();
        g_object_unref(socket);
        if (config) quiche_config_free(config);
        if (settings) quiche_h3_config_free(settings);
    }
    void handshake_done(Peer &p) {
        if (!p.negotiating) return;
        p.negotiating=false;
        g_signal_emit_by_name(owner,"handshake-done",p.ip.c_str());
    }
    void release(Peer &p) {
        handshake_done(p);
        g_signal_emit_by_name(owner,"release-peer",p.ip.c_str());
    }
    void shutdown() override {
        Codec::shutdown();
        for (auto &entry:peers) release(entry.second);
    }
    bool start(const char *cert,const char *key) {
        config=quiche_config_new(QUICHE_PROTOCOL_VERSION);
        settings=quiche_h3_config_new();
        static const Byte alpn[]={2,'h','3'};
        if (!config || !settings || g_socket_get_blocking(socket) ||
            !local.take(g_socket_get_local_address(socket,nullptr)) ||
            quiche_config_set_curves_list(config,"X25519MLKEM768:X25519:P-256:P-384") ||
            quiche_config_load_cert_chain_from_pem_file(config,cert) ||
            quiche_config_load_priv_key_from_pem_file(config,key) ||
            quiche_config_set_application_protos(config,alpn,sizeof alpn)) return false;
        quiche_config_set_max_idle_timeout(config,lifetime/1000);
        quiche_config_set_disable_active_migration(config,true);
        quiche_config_set_max_recv_udp_payload_size(config,1350);
        quiche_config_set_max_send_udp_payload_size(config,1350);
        quiche_config_set_initial_max_data(config,262144);
        quiche_config_set_initial_max_stream_data_bidi_remote(config,65536);
        quiche_config_set_initial_max_stream_data_uni(config,16384);
        quiche_config_set_initial_max_streams_bidi(config,lim.streams);
        quiche_config_set_initial_max_streams_uni(config,3);
        quiche_config_set_max_connection_window(config,1048576);
        quiche_config_set_max_stream_window(config,131072);
        quiche_h3_config_set_max_field_section_size(settings,lim.bytes);
        return true;
    }
    // A bounded, one-use random challenge ties the retry to the original
    // address and both connection IDs before a TLS connection is allocated.
    Peer *accept(Address &remote,const Byte *src,size_t sn,const Byte *dst,size_t dn,
                 const Byte *token,size_t tn) {
        if (peers.size()>=maxPeers) return nullptr;
        auto now=g_get_monotonic_time();
        if (!tn) {
            if (dn<8 || challenges.size()>=maxPeers*2) return nullptr;
            Byte random[48], out[1350];
            if (!retry_random(random)) return nullptr;
            auto n=quiche_retry(src,sn,dst,dn,random,16,random+16,32,
                                QUICHE_PROTOCOL_VERSION,out,sizeof out);
            if (n>0) {
                challenges.emplace(binary(random+16,32),Challenge{remote,binary(random,16),
                                   binary(dst,dn),now+3000000});
                remote.send(socket,out,n);
            }
            return nullptr;
        }
        auto it=challenges.find(binary(token,tn));
        if (it==challenges.end()) return nullptr;
        auto &c=it->second;
        if (!(c.remote==remote) || c.expires<=now || c.cid!=binary(dst,dn)) return nullptr;
        auto ip=remote.ip();
        gboolean admitted=false;
        if (!ip.empty()) g_signal_emit_by_name(owner,"admit-peer",ip.c_str(),&admitted);
        if (!admitted) {challenges.erase(it);return nullptr;}
        auto *q=quiche_accept(dst,dn,bytes(c.original),c.original.size(),local.ptr(),local.size,
                              remote.ptr(),remote.size,config);
        challenges.erase(it);
        if (!q) {
            g_signal_emit_by_name(owner,"handshake-done",ip.c_str());
            g_signal_emit_by_name(owner,"release-peer",ip.c_str());
            return nullptr;
        }
        auto &p=peers[binary(dst,dn)];
        p.ip=std::move(ip);
        p.quic=q;
        p.remote=remote;
        return &p;
    }
    void receive(Byte *packet,size_t n,Address &remote) {
        Byte src[20],dst[20],token[64],type=0;
        size_t sn=sizeof src,dn=sizeof dst,tn=sizeof token;
        uint32_t version=0;
        if (quiche_header_info(packet,n,16,&version,&type,src,&sn,dst,&dn,token,&tn)<0) return;
        auto it=peers.find(binary(dst,dn));
        Peer *p=nullptr;
        if (it!=peers.end()) p=&it->second;
        else if (type==1 && n>=1200 && version==QUICHE_PROTOCOL_VERSION)
            p=accept(remote,src,sn,dst,dn,token,tn);
        if (!p || !(remote==p->remote)) return;
        quiche_recv_info info{remote.ptr(),remote.size,local.ptr(),local.size};
        quiche_conn_recv(p->quic,packet,n,&info);
    }
    struct HeaderContext {Message &msg; const Limits &limits;};
    static int header(Byte *k,size_t kn,Byte *v,size_t vn,void *ctx) {
        auto &c=*static_cast<HeaderContext*>(ctx);
        if (kn>c.limits.bytes || vn>c.limits.bytes) return -1;
        return c.msg.add(binary(k,kn),binary(v,vn),c.limits)?0:-1;
    }
    bool event(Peer &p,uint64_t stream,quiche_h3_event *ev) {
        auto type=quiche_h3_event_type(ev);
        auto it=p.streams.find(stream);
        if (type==QUICHE_H3_EVENT_HEADERS) {
            if (it!=p.streams.end() || messages.size()>=lim.streams ||
                p.streams.size()>=lim.streams) return false;
            int64_t id=++serial;
            p.streams.emplace(stream,id);
            auto &msg=messages.try_emplace(id,budget.get()).first->second;
            msg.wire=stream;
            msg.peer=p.ip;
            HeaderContext context{msg,lim};
            if (quiche_h3_event_for_each_header(ev,header,&context)!=0) return false;
            if (quiche_h3_event_headers_has_more_frames(ev) && !begin_upload(msg)) {
                // H3_REQUEST_REJECTED. Other streams on this peer can continue.
                quiche_conn_stream_shutdown(p.quic,stream,QUICHE_SHUTDOWN_READ,0x10b);
                quiche_conn_stream_shutdown(p.quic,stream,QUICHE_SHUTDOWN_WRITE,0x10b);
                discard(id);
                p.streams.erase(stream);
            }
            return true;
        }
        if (type==QUICHE_H3_EVENT_RESET) {
            if (it!=p.streams.end()) {
                discard(it->second);
                p.streams.erase(it);
            }
            return true;
        }
        if (type==QUICHE_H3_EVENT_FINISHED)
            return it!=p.streams.end() && complete(it->second);
        if (type!=QUICHE_H3_EVENT_DATA) return true;
        if (it==p.streams.end()) return false;
        auto &msg=messages.at(it->second);
        if (msg.ready) return false;
        Byte buf[16384];
        while (true) {
            auto n=quiche_h3_recv_body(p.h3,p.quic,stream,buf,sizeof buf);
            if (n==QUICHE_H3_ERR_DONE || !n) return true;
            if (n<0 || size_t(n)>lim.body-msg.body.size() || !msg.append(buf,n)) return false;
        }
    }
    bool process(Peer &p) {
        if (!p.h3) p.h3=quiche_h3_conn_new_with_transport(p.quic,settings);
        if (!p.h3) return false;
        for (int j=0;j<64;++j) {
            quiche_h3_event *ev=nullptr;
            auto stream=quiche_h3_conn_poll(p.h3,p.quic,&ev);
            if (stream==QUICHE_H3_ERR_DONE) break;
            if (stream<0) return false;
            bool ok=event(p,stream,ev);
            quiche_h3_event_free(ev);
            if (!ok) return false;
        }
        for (auto it=p.streams.begin();it!=p.streams.end();) {
            auto &msg=messages.at(it->second);
            if (!msg.answered) {++it; continue;}
            // QUIC flow control may delay either headers or data. Keep the
            // response until each part has actually entered the transport.
            if (!msg.response.empty()) {
                std::vector<quiche_h3_header> fields;
                for (auto &[k,v]:msg.response)
                    fields.push_back({bytes(k),k.size(),bytes(v),v.size()});
                int rv=quiche_h3_send_response(p.h3,p.quic,msg.wire,fields.data(),
                                               fields.size(),msg.body.empty() && !msg.wants_data());
                if (rv==QUICHE_H3_ERR_STREAM_BLOCKED || rv==QUICHE_H3_ERR_DONE) {++it;continue;}
                if (rv<0) return false;
                msg.response.clear();
            }
            // Open-ended producers finish with a zero-length FIN after
            // the previous chunk has passed through QUIC flow control.
            if (!msg.body.empty() || (msg.downloading && !msg.wants_data())) {
                auto n=quiche_h3_send_body(p.h3,p.quic,msg.wire,bytes(msg.body)+msg.sent,
                                           msg.body.size()-msg.sent,!msg.wants_data());
                if (n==QUICHE_H3_ERR_DONE || n==QUICHE_H3_ERR_STREAM_BLOCKED) {++it;continue;}
                if (n<0) return false;
                msg.sent+=n;
                if (msg.sent<msg.body.size()) {++it;continue;}
                if (msg.wants_data()) { msg.clear_body(); msg.sent=0; }
            }
            if (msg.wants_data()) {++it;continue;}
            discard(it->second);
            it=p.streams.erase(it);
        }
        return true;
    }
    void cancel(int64_t id) override {
        auto wire=messages.at(id).wire;
        for (auto &entry:peers) {
            auto &p=entry.second;
            auto it=p.streams.find(wire);
            if (it==p.streams.end() || it->second!=id) continue;
            quiche_conn_stream_shutdown(p.quic,wire,QUICHE_SHUTDOWN_WRITE,0x10c);
            p.streams.erase(it);
            break;
        }
        discard(id);
    }
    guint expire(gint64 now,guint body,guint write) override {
        guint count=0;
        for (auto &entry:peers) {
            auto &p=entry.second;
            for (auto it=p.streams.begin();it!=p.streams.end();) {
                auto msg=messages.find(it->second);
                if (msg==messages.end() || !msg->second.overdue(now,body,write)) {++it;continue;}
                // H3_REQUEST_CANCELLED, scoped to this bidirectional stream.
                quiche_conn_stream_shutdown(p.quic,it->first,QUICHE_SHUTDOWN_READ,0x10c);
                quiche_conn_stream_shutdown(p.quic,it->first,QUICHE_SHUTDOWN_WRITE,0x10c);
                discard(msg);
                it=p.streams.erase(it);
                ++count;
            }
        }
        return count;
    }
    bool step(bool readable) override {
        // One spare byte distinguishes a truncated datagram from an exact fit.
        constexpr size_t capacity=2048;
        Byte packet[capacity+1];
        if (readable) for (int i=0;i<32;++i) {
            GSocketAddress *addr=nullptr;
            auto n=g_socket_receive_from(socket,&addr,reinterpret_cast<gchar*>(packet),
                                         sizeof packet,nullptr,nullptr);
            if (n<0) break;
            Address from;
            if (from.take(addr) && n>0 && size_t(n)<=capacity) receive(packet,n,from);
        }
        auto now=g_get_monotonic_time();
        for (auto it=challenges.begin();it!=challenges.end();) {
            if (it->second.expires<=now) it=challenges.erase(it);
            else ++it;
        }
        for (auto it=peers.begin();it!=peers.end();) {
            auto &p=it->second;
            if (quiche_conn_timeout_as_millis(p.quic)==0) quiche_conn_on_timeout(p.quic);
            auto established=quiche_conn_is_established(p.quic);
            if (quiche_conn_is_closed(p.quic) || now-p.started>lifetime ||
                (p.negotiating && now-p.started>=handshake_us)) {
                for (auto &s:p.streams) discard(s.second);
                release(p);
                it=peers.erase(it);
                continue;
            }
            if (established) handshake_done(p);
            if (established && !quiche_conn_is_draining(p.quic) && !process(p)) {
                for (auto &s:p.streams) discard(s.second);
                p.streams.clear();
                p.close();
            }
            for (int j=0;j<32;++j) {
                quiche_send_info info{};
                auto n=quiche_conn_send(p.quic,packet,1350,&info);
                if (n<=0) break;
                p.remote.send(socket,packet,n);
            }
            ++it;
        }
        return true;
    }
    bool respond(int64_t id,const Fields &headers) override {
        messages.at(id).response=headers;
        return true;
    }
};
}
Codec *make_h3(Limits l,GSocket *s,const char *cert,const char *key,unsigned n,unsigned ms) {
    auto endpoint=std::make_unique<Endpoint>(l,s,n,ms);
    return endpoint->start(cert,key)?endpoint.release():nullptr;
}
