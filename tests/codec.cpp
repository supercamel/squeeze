// Unit coverage for the application-owned field boundary shared by H2 and H3.
#include "../native/codec.hpp"
#include <array>
#include <iostream>
#include <stdexcept>

static unsigned count;
static void check(bool result) {
    if (!result) throw std::runtime_error("codec case " + std::to_string(count));
    ++count;
}
// Every legal order of the four pseudo-fields, with each required field
// missing, repeated, or placed after an ordinary header.
static void pseudo_fields() {
    const Fields fields={{":method","GET"},{":scheme","https"},
                         {":authority","example.test"},{":path","/file"}};
    constexpr Limits lim{1024,8,2048,4};
    std::array<unsigned,4> order{0,1,2,3};
    do {
        Message m;
        for (auto i:order) check(m.add(fields[i].first,fields[i].second,lim));
        for (auto exclude:order) {
            auto &[k,v]=fields[exclude];
            auto repeated=m;
            check(!repeated.add(k,v,lim));
            Message incomplete;
            for (auto i:order) {
                if (i!=exclude) check(incomplete.add(fields[i].first,fields[i].second,lim));
            }
            check(!incomplete.finish());
            check(incomplete.add("accept","text/plain",lim));
            check(!incomplete.add(k,v,lim));
        }
        check(m.finish());
        check(m.method=="GET" && m.scheme=="https" && m.authority=="example.test" &&
              m.path=="/file" && m.fields.empty());
    } while (std::next_permutation(order.begin(),order.end()));
}

static void field_limits() {
    for (size_t size=0;size<=256;++size) {
        std::string value(size,'a');
        // "x: " + value + one separator in the normalized block.
        const size_t bytes=size+4+1;
        for (size_t limit=bytes-1;limit<=bytes+1;++limit) {
            Message m;
            bool accepted=m.add("x",value,{limit,8,2048,4});
            check(accepted==(limit>=bytes));
            if (accepted) check(m.fields=="\nx: "+value && m.bytes==bytes);
        }
    }
    constexpr Limits lim{1024,8,2048,4};
    for (unsigned i=0;i<256;++i) {
        std::string item(1,char(i));
        const bool visible=i>=33 && i<=126;
        for (auto key:{":method",":authority",":scheme",":path"}) {
            Message m;
            check(m.add(key,"a"+item+"b",lim)==visible);
        }
        Message left,right;
        check(left.add("x",item+"a",lim)==visible);
        check(right.add("x","a"+item,lim)==visible);
    }
}

int main() {
    pseudo_fields();
    field_limits();
    constexpr Limits lim{1024,8,2048,4};
    Message base;
    check(base.add(":method","GET",lim));
    check(base.add(":path","/test",lim));
    check(base.add(":scheme","https",lim));
    check(!base.finish());
    check(base.add(":authority","localhost",lim));
    auto valid=base;
    check(valid.add("content-type","text/plain",lim));
    check(valid.add("te","trailers",lim));
    check(valid.finish());
    check(!valid.finish());
    check(!valid.add("extra","header",lim));
    for (auto name: {"connection","upgrade","transfer-encoding","proxy-connection","host",
                     "keep-alive","te","",":method",":path",":scheme",":authority",":other",
                     "Content-Type","X","a b","a:b","a\r","\n","\t"}) {
        Message msg=base;
        check(!msg.add(name,"x",lim));
    }
    for (auto name:{":method",":path",":scheme",":authority"}) {
        Message m;
        check(!m.add(name,"",lim));
        Message other;
        check(other.add("x","y",lim));
        check(!other.add(name,"a",lim));
    }
    for (unsigned c=0;c<256;++c) {
        Message msg=base;
        auto field=std::string("a")+char(c)+"b";
        check(msg.add("x",field,lim)==(c>=32 && c<127));
    }
    check(!Message{}.add("x"," abc",lim));
    check(!Message{}.add("x","abc ",lim));
    check(!Message{}.add("x",std::string(1025,'a'),lim));
    for (size_t i=0;i<lim.fields;++i) check(base.add("a","b",lim));
    check(!base.add("extra","over limit",lim));
    std::cout << "PASS " << count << " native field checks\n";
}
