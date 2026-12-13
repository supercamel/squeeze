#include "codec.hpp"

struct _SqMuxBudget {
    GObject parent;
    guint capacity,used;
};
G_DEFINE_TYPE(SqMuxBudget, sq_mux_budget, G_TYPE_OBJECT)
static void sq_mux_budget_class_init(SqMuxBudgetClass*) {}
static void sq_mux_budget_init(SqMuxBudget*) {}
SqMuxBudget *sq_mux_budget_new(guint capacity) {
    auto *pool=SQ_MUX_BUDGET(g_object_new(SQ_MUX_TYPE_BUDGET,nullptr));
    pool->capacity=capacity;
    return pool;
}
guint sq_mux_budget_used(SqMuxBudget *self) {return self->used;}

BufferedMessage::~BufferedMessage() {
    if (pool) pool->used-=body.size();
}
bool BufferedMessage::append(const void *data,size_t n) {
    if (!n) return true;
    if (pool && n>pool->capacity-pool->used) return false;
    body.append(static_cast<const char*>(data),n);
    if (pool) pool->used+=n;
    return true;
}
void BufferedMessage::clear_body() {
    if (pool) pool->used-=body.size();
    std::string().swap(body);
}

struct _SqMuxSession {
    GObject parent;
    Codec *codec;
};
G_DEFINE_TYPE(SqMuxSession, sq_mux_session, G_TYPE_OBJECT)

gboolean sq_mux_session_set_budget(SqMuxSession *self,SqMuxBudget *budget) {
    auto *c=self->codec;
    if (!c || !budget || c->budget || !c->messages.empty()) return false;
    c->budget.reset(SQ_MUX_BUDGET(g_object_ref(budget)));
    return true;
}
gboolean sq_mux_session_enable_admission(SqMuxSession *self,guint handshake_ms) {
    auto *c=self->codec;
    if (!c || c->admission || !handshake_ms || !c->messages.empty()) return false;
    c->handshake_us=gint64(handshake_ms)*1000;
    c->admission=true;
    return true;
}
void sq_mux_session_close(SqMuxSession *self) {
    std::unique_ptr<Codec> codec(self->codec);
    self->codec=nullptr;
    if (codec) codec->shutdown();
}
static void finalize(GObject *obj) {
    // Only explicit shutdown may call the VM.
    delete SQ_MUX_SESSION(obj)->codec;
    G_OBJECT_CLASS(sq_mux_session_parent_class)->finalize(obj);
}
static void sq_mux_session_class_init(SqMuxSessionClass *klass) {
    G_OBJECT_CLASS(klass)->finalize=finalize;
    g_signal_new("admit-upload",G_TYPE_FROM_CLASS(klass),G_SIGNAL_RUN_LAST,0,
                 nullptr,nullptr,nullptr,G_TYPE_BOOLEAN,1,G_TYPE_STRING);
    g_signal_new("release-upload",G_TYPE_FROM_CLASS(klass),G_SIGNAL_RUN_LAST,0,
                 nullptr,nullptr,nullptr,G_TYPE_NONE,1,G_TYPE_STRING);
    g_signal_new("handshake-done",G_TYPE_FROM_CLASS(klass),G_SIGNAL_RUN_LAST,0,
                 nullptr,nullptr,nullptr,G_TYPE_NONE,1,G_TYPE_STRING);
    g_signal_new("admit-peer",G_TYPE_FROM_CLASS(klass),G_SIGNAL_RUN_LAST,0,
                 nullptr,nullptr,nullptr,G_TYPE_BOOLEAN,1,G_TYPE_STRING);
    g_signal_new("release-peer",G_TYPE_FROM_CLASS(klass),G_SIGNAL_RUN_LAST,0,
                 nullptr,nullptr,nullptr,G_TYPE_NONE,1,G_TYPE_STRING);
}
static void sq_mux_session_init(SqMuxSession*) {}
static SqMuxSession *wrap(Codec *codec) {
    if (!codec) return nullptr;
    auto *self=SQ_MUX_SESSION(g_object_new(SQ_MUX_TYPE_SESSION,nullptr));
    self->codec=codec;
    codec->owner=self;
    return self;
}

// Validate the representation before passing any string across the GI boundary.
// Pseudo-fields are unique, precede regular fields and cannot create extra lines.
bool Message::add(std::string_view k, std::string_view v, const Limits& lim) {
    if (ready || k.empty() || k.size()>lim.bytes || v.size()>lim.bytes ||
        (bytes+=k.size()+v.size()+4)>lim.bytes || ++count>lim.fields+4) return false;
    for (unsigned char c : v) if (c<32 || c>126) return false;
    if (!v.empty() && (v.front()==' ' || v.back()==' ')) return false;
    if (k.front()==':') {
        if (!fields.empty() || v.empty() || v.find(' ')!=v.npos) return false;
        std::string *dst=nullptr;
        if (k==":method") dst=&method;
        if (k==":path") dst=&path;
        if (k==":scheme") dst=&scheme;
        if (k==":authority") dst=&authority;
        if (!dst || !dst->empty()) return false;
        *dst=v;
        return true;
    }
    for (unsigned char c : k)
        if (c<33 || c>126 || c==':' || g_ascii_isupper(c)) return false;
    if (k=="connection" || k=="upgrade" || k=="transfer-encoding" || k=="keep-alive" ||
        k=="proxy-connection" || k=="host" || (k=="te" && v!="trailers")) return false;
    fields.append("\n").append(k).append(": ").append(v);
    return true;
}
bool Message::finish() {
    if (ready || method.empty() || path.empty() || authority.empty() || scheme!="https") return false;
    ready=true;
    return true;
}

SqMuxSession *sq_mux_session_new_http2(guint h,guint f,guint b,guint s) {
    return wrap(make_h2({h,f,b,s}));
}
SqMuxSession *sq_mux_session_new_http3(GSocket *sock,const gchar *cert,const gchar *key,
                                     guint h,guint f,guint b,guint s,guint n,guint idle) {
#ifdef WITH_QUICHE
    return wrap(make_h3({h,f,b,s},sock,cert,key,n,idle));
#else
    (void)sock; (void)cert; (void)key; (void)h; (void)f; (void)b; (void)s; (void)n; (void)idle;
    return nullptr;
#endif
}
gboolean sq_mux_session_feed(SqMuxSession *self,GBytes *bytes) {
    gsize n;
    auto p=static_cast<const uint8_t*>(g_bytes_get_data(bytes,&n));
    return self->codec && n && self->codec->feed(p,n);
}
GBytes *sq_mux_session_output(SqMuxSession *self) {return self->codec?self->codec->output():nullptr;}
gboolean sq_mux_session_step(SqMuxSession *self,gboolean read) {return self->codec && self->codec->step(read);}
guint sq_mux_session_expire(SqMuxSession *self,guint body,guint write) {
    return self->codec?self->codec->expire(g_get_monotonic_time(),body,write):0;
}
gint64 sq_mux_session_next(SqMuxSession *self) {
    if (!self->codec) return -1;
    auto &c=*self->codec;
    while (!c.ready.empty()) {
        auto id=c.ready.front();
        c.ready.pop_front();
        if (c.messages.count(id)) return id;
    }
    return -1;
}
gboolean sq_mux_session_is_pending(SqMuxSession *self,gint64 id) {
    if (!self->codec) return false;
    auto &m=self->codec->messages;
    auto i=m.find(id);
    return i!=m.end() && i->second.ready && !i->second.answered;
}
gchar *sq_mux_session_peer_ip(SqMuxSession *self,gint64 id) {
    if (!sq_mux_session_is_pending(self,id)) return nullptr;
    const auto &ip=self->codec->messages.at(id).peer;
    return ip.empty()?nullptr:g_strdup(ip.c_str());
}
gchar *sq_mux_session_head(SqMuxSession *self,gint64 id) {
    if (!self->codec) return nullptr;
    auto &m=self->codec->messages;
    auto i=m.find(id);
    if (i==m.end()) return nullptr;
    auto &r=i->second;
    return g_strdup((r.method+" "+r.path+" HTTP/1.1\nhost: "+r.authority+r.fields).c_str());
}
static BufferedMessage *request_body(SqMuxSession *self,gint64 id) {
    if (!self->codec) return nullptr;
    auto &m=self->codec->messages;
    auto i=m.find(id);
    if (i==m.end() || !i->second.ready || i->second.answered || i->second.taken) return nullptr;
    return &i->second;
}
gint64 sq_mux_session_body_size(SqMuxSession *self,gint64 id) {
    auto *r=request_body(self,id);
    return r?gint64(r->body.size()):-1;
}
GBytes *sq_mux_session_body(SqMuxSession *self,gint64 id) {
    auto *r=request_body(self,id);
    return r?g_bytes_new(r->body.data(),r->body.size()):nullptr;
}
GBytes *sq_mux_session_take_body(SqMuxSession *self,gint64 id) {
    auto *r=request_body(self,id);
    if (!r) return nullptr;
    auto *bytes=g_bytes_new(r->body.data(),r->body.size());
    r->clear_body();
    r->taken=true;
    return bytes;
}
static gboolean respond(SqMuxSession *self,gint64 id,const gchar *header,GBytes *body,guint length,bool open_ended=false) {
    if (!self->codec) return false;
    auto &codec=*self->codec;
    auto it=codec.messages.find(id);
    if (it==codec.messages.end() || !it->second.ready || it->second.answered) return false;
    // Only the Squirrel response serializer supplies these fields.
    std::string_view raw(header);
    size_t pos=raw.find("\r\n");
    if (pos==raw.npos || pos<12) return false;
    Fields fields={{":status",std::string(raw.substr(9,3))}};
    while (true) {
        pos+=2;
        auto end=raw.find("\r\n",pos);
        if (end==raw.npos) return false;
        if (end==pos) break;
        auto sep=raw.find(": ",pos);
        if (sep>=end) return false;
        std::string k(raw.substr(pos,sep-pos));
        for (char& c:k) c=g_ascii_tolower(c);
        fields.emplace_back(k,raw.substr(sep+2,end-sep-2));
        pos=end;
    }
    gsize n=0;
    auto p=body?static_cast<const char*>(g_bytes_get_data(body,&n)):nullptr;
    auto &r=it->second;
    r.clear_body();
    // Queued responses compete with uploads for the same pool. Never send
    // the original headers if its representation could not be queued.
    if (!r.append(p,n))
        fields={{":status","503"},{"cache-control","no-store"},{"content-length","0"}};
    r.remaining=length;
    r.open_ended=open_ended;
    r.downloading=r.wants_data();
    r.started=g_get_monotonic_time();
    r.answered=true;
    if (codec.respond(id,fields)) return true;
    codec.cancel(id);
    return false;
}
gboolean sq_mux_session_respond(SqMuxSession *self,gint64 id,const gchar *header,GBytes *body) {
    return body && respond(self,id,header,body,0);
}
gboolean sq_mux_session_begin_download(SqMuxSession *self,gint64 id,const gchar *header,guint length) {
    return length && respond(self,id,header,nullptr,length);
}
gboolean sq_mux_session_begin_stream(SqMuxSession *self,gint64 id,const gchar *header) {
    return respond(self,id,header,nullptr,0,true);
}
// -1 means closed or complete, 0 means backpressure, 1 accepts one chunk.
gint sq_mux_session_download_state(SqMuxSession *self,gint64 id) {
    if (!self->codec) return -1;
    auto &messages=self->codec->messages;
    auto it=messages.find(id);
    if (it==messages.end() || !it->second.wants_data()) return -1;
    return it->second.body.empty()?1:0;
}
gboolean sq_mux_session_write_download(SqMuxSession *self,gint64 id,GBytes *chunk) {
    if (!chunk || sq_mux_session_download_state(self,id)!=1) return false;
    auto &r=self->codec->messages.at(id);
    gsize n;
    auto data=g_bytes_get_data(chunk,&n);
    if (!n || (!r.open_ended && n>r.remaining) || !r.append(data,n)) return false;
    if (!r.open_ended) r.remaining-=n;
    if (self->codec->resume(id)) return true;
    self->codec->cancel(id);
    return false;
}
gboolean sq_mux_session_finish_stream(SqMuxSession *self,gint64 id) {
    if (sq_mux_session_download_state(self,id)!=1) return false;
    auto &r=self->codec->messages.at(id);
    if (!r.open_ended) return false;
    r.open_ended=false;
    if (self->codec->resume(id)) return true;
    self->codec->cancel(id);
    return false;
}
void sq_mux_session_cancel_download(SqMuxSession *self,gint64 id) {
    // Even the final chunk can be queued behind a closed flow window.
    if (!self->codec) return;
    auto &messages=self->codec->messages;
    auto it=messages.find(id);
    if (it!=messages.end() && it->second.downloading) self->codec->cancel(id);
}
