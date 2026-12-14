// A one-shot configuration compiler. Never register SQGI imports, the standard
// libraries or the process environment in the VM that evaluates site scripts.
#include <squirrel.h>
#include <sqgi_json.h>
#include <glib.h>
#include <fcntl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>
#include <cstdio>
#include <cstring>
#include <set>
#include <string>

namespace {
int root;
std::set<std::string> sources;
size_t remaining = 512 * 1024;
constexpr SQInteger maxOutput = 256 * 1024;

// Walk the path one directory at a time. No symlinks, absolute paths,
// parent references, special files or ambiguous spellings of an include.
int openSource(const std::string &name) {
    if (name.size() < 5 || name.compare(name.size()-4, 4, ".nut") != 0 ||
        name.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
                               "0123456789-._/ ") != std::string::npos) return -1;
    int dir = dup(root);
    size_t pos = 0;
    while (dir >= 0) {
        auto slash = name.find('/', pos);
        auto part = name.substr(pos, slash-pos);
        int fd = -1;
        if (!part.empty() && part != "." && part != "..")
            fd = openat(dir, part.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW |
                        O_NONBLOCK | (slash == name.npos ? 0 : O_DIRECTORY));
        close(dir);
        if (slash == name.npos) return fd;
        pos = slash + 1;
        dir = fd;
    }
    return -1;
}

SQInteger load(HSQUIRRELVM vm) {
    const char *path;
    SQInteger len;
    if (SQ_FAILED(sq_getstringandsize(vm, 2, &path, &len)) || len < 1 || len > 512 ||
        sources.size() >= 64 || !sources.emplace(path, len).second)
        return sq_throwerror(vm, "invalid or repeated include");
    std::string name(path, len);
    int fd = openSource(name);
    struct stat info{};
    bool ok = fd >= 0 && !fstat(fd, &info) && S_ISREG(info.st_mode) &&
              info.st_size > 0 && size_t(info.st_size) <= remaining;
    std::string bytes;
    if (ok) {
        bytes.resize(info.st_size);
        remaining -= bytes.size();
        ok = read(fd, bytes.data(), bytes.size()) == info.st_size &&
             g_utf8_validate(bytes.data(), bytes.size(), nullptr);
    }
    if (fd >= 0) close(fd);
    if (!ok) return sq_throwerror(vm, "cannot load configuration source");
    if (SQ_FAILED(sq_compilebuffer(vm, bytes.data(), bytes.size(), name.c_str(), SQTrue)))
        return SQ_ERROR;
    return 1;
}

// Capture only these two primitives and replace the root before compiling
// user code. Snapshot options at registration, even if a loop reuses a table.
constexpr char builder[] = R"nut(
local encode=sqgi.json.stringify, reset=setroottable
return function(load,entry) {
    reset({})
    local records=[], size=0
    local add=function(record) {
        local text=encode(record)
        size+=text.len()+1
        if (records.len()>=512 || size>=262144) throw "configuration too large"
        records.append(text)
    }
    local server={}
    server.https <- function(port,options) {add(["https",port,options])}
    server.acme <- function(name,options=null) {add(["acme",name,options])}
    server.certificate <- function(name,cert,key) {add(["certificate",name,cert,key])}
    server.static_site <- function(name,dir,options={}) {add(["static",name,dir,options])}
    server.application <- function(name,manifest,options={}) {add(["application",name,manifest,options])}
    server.redirectHttp <- function(port=80) {add(["redirect",port])}
    server.proxy <- function(name,url,options={}) {add(["proxy",name,url,options])}
    server.include <- function(path) {
        local install=load(path)()
        if (typeof install!="function") throw "expected return function(server)"
        install(server)
    }
    server.include(entry)
    return "["+records.join(",")+"]"
}
)nut";

bool limit(int key, rlim_t cap) {
    struct rlimit current{};
    if (getrlimit(key, &current)) return false;
    current.rlim_cur = current.rlim_max = std::min(current.rlim_max, cap);
    return setrlimit(key, &current) == 0;
}
}

int main(int argc, char **argv) {
    alarm(4);
    if (argc != 3 || !limit(RLIMIT_CPU, 2) || !limit(RLIMIT_CORE, 0) ||
        !limit(RLIMIT_AS, 512*1024*1024) || !limit(RLIMIT_NOFILE, 32)) return 1;
    root = open(argv[1], O_DIRECTORY | O_RDONLY | O_CLOEXEC);
    if (root < 0) return 1;
    auto vm = sq_open(256);
    if (!vm) return 1;
    sq_setcompilererrorhandler(vm, [](HSQUIRRELVM, const char *, const char *file,
                                     SQInteger line, SQInteger col) {
        fprintf(stderr, "%s:%lld:%lld: configuration syntax error\n", file, line, col);
    });
    // Report only the source location, never a script's thrown value.
    sq_enabledebuginfo(vm, SQTrue);
    sq_newclosure(vm, [](HSQUIRRELVM v) -> SQInteger {
        SQStackInfos info{};
        for (SQInteger i = 1; i < 64 && SQ_SUCCEEDED(sq_stackinfos(v, i, &info)); ++i) {
            if (info.source && sources.count(info.source)) {
                fprintf(stderr, "%s:%lld: configuration evaluation failed\n", info.source, info.line);
                break;
            }
        }
        return 0;
    }, 0);
    sq_seterrorhandler(vm);
    sq_pushroottable(vm);
    sq_pushstring(vm, "sqgi", -1);
    sq_newtable(vm);
    sq_newslot(vm, -3, SQFalse);
    sq_poptop(vm);
    sqgi_json_register_helpers(vm);
    if (SQ_FAILED(sq_compilebuffer(vm, builder, sizeof(builder)-1, "builder", SQTrue))) return 1;
    sq_pushroottable(vm);
    if (SQ_FAILED(sq_call(vm, 1, SQTrue, SQFalse))) return 1;
    sq_pushnull(vm);
    sq_newclosure(vm, load, 0);
    sq_pushstring(vm, argv[2], -1);
    if (SQ_FAILED(sq_call(vm, 3, SQTrue, SQTrue))) return 1;
    const char *result;
    SQInteger len;
    if (SQ_FAILED(sq_getstringandsize(vm, -1, &result, &len)) || len < 2 || len > maxOutput)
        return 1;
    bool ok = fwrite(result, 1, len, stdout) == size_t(len);
    sq_close(vm);
    close(root);
    return ok ? 0 : 1;
}
