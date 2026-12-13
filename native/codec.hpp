#pragma once
#include "sq-mux.h"
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

using Fields = std::vector<std::pair<std::string,std::string>>;
struct Limits {
    size_t bytes, fields, body, streams;
};
struct Message {
    uint64_t wire=0;
    std::string method, path, authority, scheme, fields;
    size_t bytes=0, count=0, sent=0;
    bool ready=false, answered=false;
    Fields response;

    bool add(std::string_view name, std::string_view value, const Limits& lim);
    bool finish();
};

// Each stream owns exactly one charge. Map erasure covers completion, reset,
// peer expiry and session teardown, including partially received messages.
struct BufferedMessage final : Message {
    SqMuxBudget *pool;
    std::string peer;
    std::string body;
    bool taken=false,reading=false,deferred=false;
    // Bytes still owed by the producer, excluding the one queued chunk.
    guint remaining=0;
    bool downloading=false;
    bool open_ended=false;
    bool wants_data() const { return open_ended || remaining; }
    gint64 started=g_get_monotonic_time();
    bool overdue(gint64 now,guint body_ms,guint write_ms) const {
        if (ready && !answered) return false; // Squirrel owns handler deadlines.
        return now-started>=gint64(answered?write_ms:body_ms)*1000;
    }
    explicit BufferedMessage(SqMuxBudget *b): pool(b) {}
    BufferedMessage(const BufferedMessage&) = delete;
    BufferedMessage& operator=(const BufferedMessage&) = delete;
    ~BufferedMessage();
    bool append(const void *data,size_t n);
    void clear_body();
};

struct Codec {
    Limits lim;
    SqMuxSession *owner=nullptr; // borrowed, only for synchronous peer events
    bool admission=false;
    gint64 handshake_us=10000000;
    // All VM callbacks run on the owning loop. Finalization never calls into
    // Squirrel. Explicit shutdown and stream cleanup return live reservations.
    bool begin_upload(BufferedMessage &m) {
        if (!admission) return true;
        gboolean accepted=false;
        g_signal_emit_by_name(owner,"admit-upload",m.peer.c_str(),&accepted);
        m.reading=accepted;
        return accepted;
    }
    void end_upload(BufferedMessage &m) {
        if (!m.reading) return;
        m.reading=false;
        g_signal_emit_by_name(owner,"release-upload",m.peer.c_str());
    }
    virtual void shutdown() {
        for (auto &entry:messages) end_upload(entry.second);
    }
    // Destroy messages before releasing their borrowed pool.
    std::unique_ptr<SqMuxBudget,decltype(&g_object_unref)> budget{nullptr,g_object_unref};
    std::map<int64_t,BufferedMessage> messages;
    auto discard(decltype(messages)::iterator it) {
        end_upload(it->second);
        return messages.erase(it);
    }
    void discard(int64_t id) {
        auto it=messages.find(id);
        if (it!=messages.end()) discard(it);
    }
    std::deque<int64_t> ready;
    explicit Codec(Limits l): lim(l) {}
    virtual ~Codec() = default;
    virtual bool feed(const uint8_t*, size_t) { return false; }
    virtual GBytes* output() { return nullptr; }
    virtual bool step(bool) { return false; }
    virtual guint expire(gint64,guint,guint)=0;
    virtual bool respond(int64_t, const Fields&) = 0;
    virtual bool resume(int64_t) { return true; }
    virtual void cancel(int64_t) = 0;
    bool complete(int64_t id) {
        auto m=messages.find(id);
        if (m==messages.end() || !m->second.finish()) return false;
        end_upload(m->second);
        ready.push_back(id);
        return true;
    }
};
Codec *make_h2(Limits);
Codec *make_h3(Limits,GSocket*,const char*,const char*,unsigned,unsigned);
