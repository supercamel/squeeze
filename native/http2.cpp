#include "codec.hpp"
#include <nghttp2/nghttp2.h>

namespace {
struct H2 final : Codec {
    nghttp2_session *session=nullptr;
    explicit H2(Limits limits): Codec(limits) {}
    ~H2() override { nghttp2_session_del(session); }

    static int begin(nghttp2_session*, const nghttp2_frame *f, void *ctx) {
        auto &h=*static_cast<H2*>(ctx);
        if (f->headers.cat!=NGHTTP2_HCAT_REQUEST || h.messages.size()>=h.lim.streams ||
            !h.messages.try_emplace(f->hd.stream_id,h.budget.get()).second)
            return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
        if (!(f->hd.flags&NGHTTP2_FLAG_END_STREAM) &&
            !h.begin_upload(h.messages.at(f->hd.stream_id))) {
            h.discard(f->hd.stream_id);
            return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
        }
        return 0;
    }
    static int header(nghttp2_session*, const nghttp2_frame *f, const uint8_t *k, size_t kn,
                      const uint8_t *v, size_t vn, uint8_t, void *ctx) {
        auto &h=*static_cast<H2*>(ctx);
        auto i=h.messages.find(f->hd.stream_id);
        if (i==h.messages.end() || !i->second.add({reinterpret_cast<const char*>(k),kn},
            {reinterpret_cast<const char*>(v),vn},h.lim))
            return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
        return 0;
    }
    static int data(nghttp2_session *s,uint8_t,int32_t id,const uint8_t *buf,size_t n,void *ctx) {
        auto &h=*static_cast<H2*>(ctx);
        auto it=h.messages.find(id);
        if (it==h.messages.end() || it->second.ready) return 0;
        if (n>h.lim.body-it->second.body.size() || !it->second.append(buf,n)) {
            h.discard(it);
            return nghttp2_submit_rst_stream(s,NGHTTP2_FLAG_NONE,id,NGHTTP2_CANCEL);
        }
        return 0;
    }
    static int frame(nghttp2_session *s,const nghttp2_frame *f,void *ctx) {
        auto &h=*static_cast<H2*>(ctx);
        if ((f->hd.type==NGHTTP2_HEADERS || f->hd.type==NGHTTP2_DATA) &&
            (f->hd.flags&NGHTTP2_FLAG_END_STREAM) && !h.complete(f->hd.stream_id))
            return nghttp2_submit_rst_stream(s,0,f->hd.stream_id,NGHTTP2_PROTOCOL_ERROR);
        return 0;
    }
    static int close(nghttp2_session*,int32_t id,uint32_t,void *ctx) {
        static_cast<H2*>(ctx)->discard(id);
        return 0;
    }
    static ssize_t read(nghttp2_session*,int32_t id,uint8_t *dst,size_t n,uint32_t *flags,
                        nghttp2_data_source*,void *ctx) {
        auto &h=*static_cast<H2*>(ctx);
        auto i=h.messages.find(id);
        if (i==h.messages.end()) return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
        auto &r=i->second;
        if (r.wants_data() && r.body.empty()) {
            r.deferred=true;
            return NGHTTP2_ERR_DEFERRED;
        }
        n=std::min(n,r.body.size()-r.sent);
        memcpy(dst,r.body.data()+r.sent,n);
        r.sent+=n;
        if (r.sent==r.body.size()) {
            if (!r.wants_data()) *flags|=NGHTTP2_DATA_FLAG_EOF;
            else { r.clear_body(); r.sent=0; }
        }
        return n;
    }
    bool resume(int64_t id) override {
        auto &r=messages.at(id);
        if (!r.deferred) return true;
        r.deferred=false;
        return nghttp2_session_resume_data(session,id)==0;
    }
    void cancel(int64_t id) override {
        nghttp2_submit_rst_stream(session,0,id,NGHTTP2_CANCEL);
        discard(id);
    }
    bool start() {
        nghttp2_session_callbacks *cb=nullptr;
        if (nghttp2_session_callbacks_new(&cb)) return false;
        nghttp2_session_callbacks_set_on_begin_headers_callback(cb,begin);
        nghttp2_session_callbacks_set_on_header_callback(cb,header);
        nghttp2_session_callbacks_set_on_data_chunk_recv_callback(cb,data);
        nghttp2_session_callbacks_set_on_frame_recv_callback(cb,frame);
        nghttp2_session_callbacks_set_on_stream_close_callback(cb,close);
        int rv=nghttp2_session_server_new(&session,cb,this);
        nghttp2_session_callbacks_del(cb);
        if (rv) return false;
        nghttp2_settings_entry settings[]={
            {NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS,static_cast<uint32_t>(lim.streams)},
            {NGHTTP2_SETTINGS_MAX_HEADER_LIST_SIZE,static_cast<uint32_t>(lim.bytes)}
        };
        return !nghttp2_submit_settings(session,0,settings,2);
    }
    guint expire(gint64 now,guint body,guint write) override {
        guint count=0;
        for (auto it=messages.begin();it!=messages.end();) {
            if (!it->second.overdue(now,body,write)) {++it;continue;}
            nghttp2_submit_rst_stream(session,0,it->first,NGHTTP2_CANCEL);
            it=discard(it);
            ++count;
        }
        return count;
    }
    bool feed(const uint8_t *p,size_t n) override {
        return nghttp2_session_mem_recv(session,p,n)==static_cast<ssize_t>(n);
    }
    GBytes *output() override {
        const uint8_t *p=nullptr;
        auto n=nghttp2_session_mem_send(session,&p);
        return n>0?g_bytes_new(p,n):nullptr;
    }
    bool respond(int64_t id,const Fields &headers) override {
        std::vector<nghttp2_nv> fields;
        for (auto &[k,v]:headers) {
            auto ptr=[](const std::string& s){return reinterpret_cast<uint8_t*>(const_cast<char*>(s.data()));};
            // The GI bridge normalizes names to lowercase. Keep private
            // values out of the connection's shared HPACK dynamic table.
            const bool sensitive=k=="set-cookie" || k=="cookie" || k=="authorization" ||
                k=="proxy-authorization" || k=="www-authenticate" || k=="proxy-authenticate" ||
                k=="authentication-info" || k=="proxy-authentication-info";
            const uint8_t flags=sensitive?NGHTTP2_NV_FLAG_NO_INDEX:NGHTTP2_NV_FLAG_NONE;
            fields.push_back({ptr(k),ptr(v),k.size(),v.size(),flags});
        }
        nghttp2_data_provider provider{};
        provider.read_callback=read;
        return !nghttp2_submit_response(session,id,fields.data(),fields.size(),
                                       messages.at(id).body.empty() && !messages.at(id).wants_data()?nullptr:&provider);
    }
};
}
Codec *make_h2(Limits l) {
    auto h=std::make_unique<H2>(l);
    return h->start()?h.release():nullptr;
}
