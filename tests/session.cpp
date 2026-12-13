// Exercise the public GI adapter and nghttp2 callbacks in memory. Each client
// and server exchange bytes directly, with no network or main loop involved.
#include "../native/sq-mux.h"
#include <nghttp2/nghttp2.h>
#include <algorithm>
#include <cstring>
#include <iostream>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
using Bytes = std::unique_ptr<GBytes, decltype(&g_bytes_unref)>;
using Session = std::unique_ptr<SqMuxSession, decltype(&g_object_unref)>;
using Client = std::unique_ptr<nghttp2_session, decltype(&nghttp2_session_del)>;

unsigned checks = 0;
std::string context;
void check(bool value, const char *description) {
    if (!value) throw std::runtime_error(context + " / " + description);
    ++checks;
}

struct Transfer {
    std::string request, response, status, cache_control;
    std::vector<std::string> never_indexed;
    size_t offset = 0;
    int closes = 0;
    uint32_t error = 0;
};

struct Pair {
    Session server{sq_mux_session_new_http2(8192, 32, 262144, 8), g_object_unref};
    Client client{nullptr, nghttp2_session_del};
    std::map<int32_t, Transfer> transfers;
    size_t width;

    static ssize_t upload(nghttp2_session*, int32_t id, uint8_t *out, size_t capacity,
                          uint32_t *flags, nghttp2_data_source*, void *ctx) {
        auto &t = static_cast<Pair*>(ctx)->transfers.at(id);
        size_t n = std::min(capacity, t.request.size() - t.offset);
        memcpy(out, t.request.data() + t.offset, n);
        t.offset += n;
        if (t.offset == t.request.size()) *flags |= NGHTTP2_DATA_FLAG_EOF;
        return n;
    }
    static int header(nghttp2_session*, const nghttp2_frame *f, const uint8_t *k, size_t kn,
                      const uint8_t *v, size_t vn, uint8_t flags, void *ctx) {
        auto &t = static_cast<Pair*>(ctx)->transfers.at(f->hd.stream_id);
        if (flags & NGHTTP2_NV_FLAG_NO_INDEX)
            t.never_indexed.emplace_back(reinterpret_cast<const char*>(k),kn);
        if (kn == 7 && !memcmp(k, ":status", kn))
            t.status.assign(reinterpret_cast<const char*>(v), vn);
        if (kn == 13 && !memcmp(k, "cache-control", kn))
            t.cache_control.append(reinterpret_cast<const char*>(v), vn);
        return 0;
    }
    static int download(nghttp2_session*, uint8_t, int32_t id, const uint8_t *buf,
                        size_t n, void *ctx) {
        auto &t = static_cast<Pair*>(ctx)->transfers.at(id);
        t.response.append(reinterpret_cast<const char*>(buf), n);
        return 0;
    }
    static int close(nghttp2_session*, int32_t id, uint32_t error, void *ctx) {
        auto &t = static_cast<Pair*>(ctx)->transfers.at(id);
        t.error = error;
        ++t.closes;
        return 0;
    }
    explicit Pair(size_t chunk, uint32_t window) : width(chunk) {
        nghttp2_session_callbacks *cb = nullptr;
        check(server && !nghttp2_session_callbacks_new(&cb), "allocate session");
        nghttp2_session_callbacks_set_on_header_callback(cb, header);
        nghttp2_session_callbacks_set_on_data_chunk_recv_callback(cb, download);
        nghttp2_session_callbacks_set_on_stream_close_callback(cb, close);
        nghttp2_session *session = nullptr;
        auto rc = nghttp2_session_client_new(&session, cb, this);
        nghttp2_session_callbacks_del(cb);
        check(!rc, "init client");
        client.reset(session);
        nghttp2_settings_entry setting{NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE, window};
        check(!nghttp2_submit_settings(session, 0, &setting, 1), "submit window");
        exchange();
    }
    int32_t submit(std::string data) {
        std::string method="POST", scheme="https", authority="example.test", path="/echo";
        std::string length=std::to_string(data.size());
        auto field=[](std::string &name, std::string &value) {
            return nghttp2_nv{reinterpret_cast<uint8_t*>(name.data()),
                reinterpret_cast<uint8_t*>(value.data()),name.size(),value.size(),NGHTTP2_NV_FLAG_NONE};
        };
        std::string m=":method", s=":scheme", a=":authority", p=":path", l="content-length";
        nghttp2_nv headers[]={field(m,method),field(s,scheme),field(a,authority),field(p,path),field(l,length)};
        nghttp2_data_provider provider{};
        provider.read_callback=upload;
        auto id=nghttp2_submit_request(client.get(),nullptr,headers,5,
                                       data.empty()?nullptr:&provider,nullptr);
        check(id>0 && transfers.try_emplace(id).second, "new stream ID");
        transfers.at(id).request=std::move(data);
        return id;
    }
    void exchange() {
        // Stop at quiescence. Extra rounds carry flow-control updates.
        for (unsigned round=0;round<4096;++round) {
            bool moved=false;
            while (true) {
                const uint8_t *buf=nullptr;
                auto n=nghttp2_session_mem_send(client.get(),&buf);
                if (n<0) throw std::runtime_error("client output failed");
                if (!n) break;
                moved=true;
                for (size_t pos=0;pos<size_t(n);pos+=width) {
                    Bytes bytes(g_bytes_new_static(buf+pos,std::min(width,size_t(n)-pos)),g_bytes_unref);
                    if (!sq_mux_session_feed(server.get(),bytes.get()))
                        throw std::runtime_error(context+" / server feed");
                }
            }
            while (true) {
                Bytes bytes(sq_mux_session_output(server.get()),g_bytes_unref);
                if (!bytes) break;
                moved=true;
                gsize n=0;
                auto *buf=static_cast<const uint8_t*>(g_bytes_get_data(bytes.get(),&n));
                for (size_t pos=0;pos<n;pos+=width) {
                    size_t len=std::min(width,n-pos);
                    if (nghttp2_session_mem_recv(client.get(),buf+pos,len)!=ssize_t(len))
                        throw std::runtime_error(context+" / client feed");
                }
            }
            if (!moved) return;
        }
        throw std::runtime_error(context+" / exchange failed to settle");
    }
    void verify_request(int32_t id) {
        auto &t=transfers.at(id);
        std::unique_ptr<gchar, decltype(&g_free)> head(sq_mux_session_head(server.get(),id),g_free);
        const std::string expected="POST /echo HTTP/1.1\nhost: example.test\ncontent-length: "+
            std::to_string(t.request.size());
        check(head && head.get()==expected,"normalized head");
        Bytes body(sq_mux_session_body(server.get(),id),g_bytes_unref);
        check(body && g_bytes_get_size(body.get())==t.request.size() &&
              (t.request.empty() || !memcmp(g_bytes_get_data(body.get(),nullptr),
                                             t.request.data(),t.request.size())),"request bytes");
    }
    bool respond(int32_t id,const std::string &data) {
        auto head="HTTP/1.1 200 OK\r\nContent-Length: "+std::to_string(data.size())+"\r\n\r\n";
        Bytes body(g_bytes_new(data.data(),data.size()),g_bytes_unref);
        return sq_mux_session_respond(server.get(),id,head.c_str(),body.get());
    }
    void released(int32_t id) {
        check(!sq_mux_session_head(server.get(),id) && !sq_mux_session_body(server.get(),id),
              "stream storage released");
        check(!respond(id,"late"),"late completion ignored");
        check(transfers.at(id).closes==1,"exactly one completion");
    }
};

std::string pattern(size_t size,unsigned seed) {
    std::string s(size,0);
    for (size_t i=0;i<size;++i) s[i]=char((i*31+seed)%256);
    return s;
}

void waves(size_t width,uint32_t window) {
    context="width="+std::to_string(width)+" window="+std::to_string(window);
    Pair pair(width,window);
    for (unsigned wave=0;wave<6;++wave) {
        std::map<int32_t,std::string> expected;
        for (auto size : {0,1,127,128,255,256,1024,4097}) {
            int id=pair.submit(pattern(size,wave));
            expected[id]=pattern(wave%2?size:4097-size,id);
        }
        pair.exchange();
        std::vector<int32_t> tickets;
        for (unsigned i=0;i<expected.size();++i) {
            auto id=sq_mux_session_next(pair.server.get());
            check(expected.count(id) && std::find(tickets.begin(),tickets.end(),id)==tickets.end(),
                  "unique ready ticket");
            pair.verify_request(id);
            tickets.push_back(id);
        }
        check(sq_mux_session_next(pair.server.get())==-1,"no extra tickets");
        for (auto it=tickets.rbegin();it!=tickets.rend();++it) {
            check(pair.respond(*it,expected.at(*it)),"answer in reverse order");
            check(!pair.respond(*it,"duplicate"),"single response per stream");
        }
        pair.exchange();
        for (auto &[id,data]:expected) {
            auto &t=pair.transfers.at(id);
            check(t.error==0 && t.status=="200" && t.response==data,"response matches stream");
            pair.released(id);
        }
    }
}
void cancellation() {
    Pair pair(17,4096);
    for (int i=0;i<64;++i) {
        context="cancellation round "+std::to_string(i);
        auto id=pair.submit(pattern(i*5,i));
        pair.exchange();
        check(sq_mux_session_is_pending(pair.server.get(),id),"pending before reset");
        if (i%2) check(sq_mux_session_next(pair.server.get())==id,"claim before cancellation");
        check(!nghttp2_submit_rst_stream(pair.client.get(),0,id,NGHTTP2_CANCEL),"cancel");
        pair.exchange();
        check(sq_mux_session_next(pair.server.get())==-1,"cancelled ticket skipped");
        check(!sq_mux_session_is_pending(pair.server.get(),id),"reset clears pending state");
        pair.released(id);
        auto next=pair.submit("next");
        pair.exchange();
        check(sq_mux_session_next(pair.server.get())==next,"next stream independent");
        check(pair.respond(next,"ok"),"respond after cancellation");
        pair.exchange();
        check(pair.transfers.at(next).response=="ok","connection reusable");
    }
}
void stream_deadline() {
    context="blocked stream write deadline";
    std::unique_ptr<SqMuxBudget, decltype(&g_object_unref)> pool(sq_mux_budget_new(64),g_object_unref);
    Pair pair(127,0);
    auto *session=pair.server.get();
    check(sq_mux_session_set_budget(session,pool.get()),"attach");
    auto slow=pair.submit(""), other=pair.submit("");
    pair.exchange();
    check(sq_mux_session_next(session)==slow && sq_mux_session_next(session)==other,"tickets");
    check(pair.respond(slow,"waiting"),"queued");
    pair.exchange();
    check(sq_mux_budget_used(pool.get())==7,"flow controlled");
    check(sq_mux_session_expire(session,0,0)==1,"expire only blocked write");
    check(sq_mux_budget_used(pool.get())==0 && !sq_mux_session_expire(session,0,0),"released once");
    check(pair.respond(other,""),"sibling still pending");
    pair.exchange();
    check(pair.transfers.at(slow).error==NGHTTP2_CANCEL,"cancelled");
    check(pair.transfers.at(other).status=="200","sibling completed");
}
void shared_budget() {
    using Pool = std::unique_ptr<SqMuxBudget, decltype(&g_object_unref)>;
    for (unsigned limit : {1,2,7,31,127,256,4097,16384,16385,65535}) {
        context="shared budget "+std::to_string(limit);
        Pool pool(sq_mux_budget_new(limit),g_object_unref);
        auto used=[&](){return sq_mux_budget_used(pool.get());};
        Pair a(101,1024), b(257,4096);
        for (auto *p:{&a,&b}) {
            check(sq_mux_session_set_budget(p->server.get(),pool.get()),"attach shared pool");
            check(!sq_mux_session_set_budget(p->server.get(),pool.get()),"one pool per session");
        }
        for (unsigned split : {0u,1u,limit/2,limit-1,limit}) {
            auto first=a.submit(pattern(split,1)), second=b.submit(pattern(limit-split,2));
            a.exchange();
            check(used()==split,"first upload");
            b.exchange();
            check(used()==limit,"both uploads exactly fit");
            check(sq_mux_session_next(a.server.get())==first &&
                  sq_mux_session_next(b.server.get())==second,"both tickets");
            check(sq_mux_session_body_size(a.server.get(),first)==split,"size before copy");
            Bytes bytes(sq_mux_session_take_body(a.server.get(),first),g_bytes_unref);
            check(bytes && g_bytes_get_size(bytes.get())==split && used()==limit-split,
                  "handoff releases native charge");
            check(!sq_mux_session_take_body(a.server.get(),first) &&
                  sq_mux_session_body_size(a.server.get(),first)==-1,"one handoff");
            check(a.respond(first,pattern(split,3)) && used()==limit,"response owns freed space");
            check(!sq_mux_session_body(a.server.get(),first),"response private");
            check(b.respond(second,pattern(limit-split+1,4)) && used()==split,
                  "oversized response becomes empty busy reply");
            b.exchange();
            check(b.transfers.at(second).status=="503" && b.transfers.at(second).response.empty(),
                  "busy reply observed by client");
            check(b.transfers.at(second).cache_control=="no-store","busy reply prevents storage");
            a.exchange();
            check(a.transfers.at(first).response==pattern(split,3) && used()==0,"both replies released");
            a.released(first);
            b.released(second);
        }
        // The first connection retains a body while a second upload exceeds
        // the remaining capacity. Only the new stream is cancelled.
        auto held=a.submit(pattern(limit/2,6));
        a.exchange();
        auto rejected=b.submit(pattern(limit-limit/2+1,7));
        b.exchange();
        check(sq_mux_session_next(b.server.get())==-1 && b.transfers.at(rejected).error!=0,
              "overflow stream cancelled");
        check(used()==limit/2,"partial upload released");
        check(!nghttp2_submit_rst_stream(a.client.get(),0,held,NGHTTP2_CANCEL),"reset held stream");
        a.exchange();
        check(!used(),"reset releases body");
        auto next=b.submit(pattern(limit,8));
        b.exchange();
        check(used()==limit && sq_mux_session_next(b.server.get())==next,"all capacity reusable");
        sq_mux_session_close(b.server.get());
        sq_mux_session_close(b.server.get());
        check(!used() && sq_mux_session_next(b.server.get())==-1 && !b.respond(next,"late"),
              "explicit close idempotent");
        a.submit(pattern(limit,9));
        a.exchange();
        check(used()==limit,"final upload");
        a.server.reset();
        check(!used(),"finalizer releases pending body");
    }
}
void incremental_downloads() {
    context="one-chunk downloads";
    Pair pair(43,4096);
    auto *s=pair.server.get();
    std::unique_ptr<SqMuxBudget,decltype(&g_object_unref)> pool(sq_mux_budget_new(8192),g_object_unref);
    check(sq_mux_session_set_budget(s,pool.get()),"attach one chunk pool");
    auto chunk=pattern(8192,33);
    Bytes data(g_bytes_new(chunk.data(),chunk.size()),g_bytes_unref);
    const char *head="HTTP/1.1 200 OK\r\nContent-Length: 131072\r\n\r\n";
    for (int stop=0;stop<=16;++stop) {
        auto id=pair.submit("");
        pair.exchange();
        check(sq_mux_session_next(s)==id,"ready for download");
        check(sq_mux_session_begin_download(s,id,head,131072),"start");
        check(!sq_mux_session_begin_download(s,id,head,131072),"only one start");
        pair.exchange(); // DATA provider must defer until the first write.
        std::string expected;
        for (int i=0;i<stop;++i) {
            check(sq_mux_session_download_state(s,id)==1,"next chunk allowed");
            check(sq_mux_session_write_download(s,id,data.get()),"accept chunk");
            check(sq_mux_budget_used(pool.get())==8192,"exact charge");
            check(!sq_mux_session_write_download(s,id,data.get()),"no overlapping chunks");
            pair.exchange();
            expected+=chunk;
            check(!sq_mux_budget_used(pool.get()),"chunk released");
        }
        if (stop<16) {
            check(sq_mux_session_write_download(s,id,data.get()),"queue before cancel");
            sq_mux_session_cancel_download(s,id);
            sq_mux_session_cancel_download(s,id);
            pair.exchange();
            check(pair.transfers.at(id).error==NGHTTP2_CANCEL,"scoped cancellation");
        } else check(!pair.transfers.at(id).error,"clean end");
        check(pair.transfers.at(id).response==expected,"ordered bytes");
        check(sq_mux_session_download_state(s,id)==-1,"terminal state");
        check(!sq_mux_budget_used(pool.get()),"pool reusable");
        pair.released(id);
    }
}

void open_ended_streams() {
    context="open-ended flow control";
    Pair pair(101,2048);
    auto *s=pair.server.get();
    std::unique_ptr<SqMuxBudget,decltype(&g_object_unref)> pool(sq_mux_budget_new(4096),g_object_unref);
    check(sq_mux_session_set_budget(s,pool.get()),"attach");
    for (int count : {0,1,2,3,32,127}) {
        auto id=pair.submit("");
        pair.exchange();
        check(sq_mux_session_next(s)==id,"claim");
        check(sq_mux_session_begin_stream(s,id,"HTTP/1.1 200 OK\r\n\r\n"),"start");
        pair.exchange();
        std::string expected;
        for (int i=0;i<count;++i) {
            auto part=pattern(4096-i,i);
            Bytes body(g_bytes_new(part.data(),part.size()),g_bytes_unref);
            check(sq_mux_session_write_download(s,id,body.get()),"chunk");
            check(!sq_mux_session_finish_stream(s,id),"must drain before FIN");
            pair.exchange();
            expected+=part;
            check(pair.transfers.at(id).response==expected,"data arrives before FIN");
            check(!pair.transfers.at(id).closes && !sq_mux_budget_used(pool.get()),"credit available");
        }
        check(sq_mux_session_finish_stream(s,id),"end stream");
        check(!sq_mux_session_finish_stream(s,id),"no duplicate FIN");
        pair.exchange();
        check(!pair.transfers.at(id).error,"clean end");
        pair.released(id);
    }
}

void private_fields() {
    context="private response fields";
    Pair pair(19,4096);
    const std::vector<std::string> names={"set-cookie","set-cookie","cookie","authorization",
        "proxy-authorization","www-authenticate","proxy-authenticate","authentication-info",
        "proxy-authentication-info"};
    for (int round=0;round<8;++round) {
        auto id=pair.submit("");
        pair.exchange();
        check(sq_mux_session_next(pair.server.get())==id,"ready");
        std::string head="HTTP/1.1 200 OK\r\nContent-Length: 0\r\n";
        for (auto name:names) {
            name.front()=g_ascii_toupper(name.front());
            head+=name+": sample=fixture\r\n";
        }
        head+="\r\n";
        Bytes empty(g_bytes_new(nullptr,0),g_bytes_unref);
        check(sq_mux_session_respond(pair.server.get(),id,head.c_str(),empty.get()),"send fields");
        pair.exchange();
        check(pair.transfers.at(id).never_indexed==names,"HPACK never-indexed fields");
        pair.released(id);
    }
}
void large_transfers() {
    Pair pair(997,32768);
    for (auto n:{16383,16384,16385,32767,32768,32769,65535,65536,65537,131072,262144}) {
        context="large transfer "+std::to_string(n);
        auto id=pair.submit(pattern(n,7));
        pair.exchange();
        check(sq_mux_session_next(pair.server.get())==id,"full upload");
        pair.verify_request(id);
        auto output=pattern(n,19);
        check(pair.respond(id,output),"large response");
        pair.exchange();
        check(pair.transfers.at(id).response==output,"flow-controlled download");
        pair.released(id);
    }
}
}

int main() {
    for (size_t width:{1,2,3,7,9,16,31,63,255,1024,16384})
        for (uint32_t window:{127,1024,65535}) waves(width,window);
    cancellation();
    large_transfers();
    stream_deadline();
    shared_budget();
    incremental_downloads();
    open_ended_streams();
    private_fields();
    std::cout<<"PASS "<<checks<<" native session checks\n";
}
