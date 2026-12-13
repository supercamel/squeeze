// Run once per policy, always as a separate disposable process. No live
// traffic or host files are needed. Both threads exercise the same rules.
#include "../native/sq-guard.h"
#include <atomic>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <thread>
#include <unistd.h>

static void denied(int result) {
    const int code=errno;
    g_assert_cmpint(result,==,-1);
    g_assert_cmpint(code,==,EPERM);
}

int main(int argc,char **argv) {
    g_assert_cmpint(argc,==,3);
    bool reads=std::strcmp(argv[1],"read-only")==0;
    g_assert_true(reads || !std::strcmp(argv[1],"preloaded"));
    const char *file=argv[2];
    int held=open(file,O_RDONLY);
    g_assert_cmpint(held,>=,0);
    std::atomic<bool> ready{false};
    auto check=[&] {
        int fd=open(file,O_RDONLY|O_CLOEXEC);
        if (reads) {
            g_assert_cmpint(fd,>=,0);
            close(fd);
        } else denied(fd);
        denied(open(file,O_RDWR));
        denied(open(file,O_WRONLY|O_APPEND));
        denied(open(file,O_RDONLY|O_TRUNC));
        denied(open(file,O_CREAT|O_RDONLY,0600));
        denied(unlink(file));
        denied(socket(AF_INET,SOCK_STREAM,0));
        denied(socket(AF_INET6,SOCK_DGRAM,0));
        denied(socket(AF_UNIX,SOCK_STREAM,0));
    };
    std::thread existing([&] {
        while (!ready.load()) std::this_thread::yield();
        check();
    });
    GError *error=nullptr;
    gboolean ok=sq_guard_lockdown(reads,&error);
    g_assert_no_error(error);
    g_assert_true(ok);
    ready.store(true);
    existing.join();
    std::thread later(check);
    later.join();
    check();
    char data[4]={};
    g_assert_cmpint(read(held,data,sizeof data),==,4);
    g_assert_cmpint(std::memcmp(data,"test",4),==,0);
    close(held);
    // A normal process creation request must be denied.
    pid_t pid=fork();
    if (!pid) _exit(0);
    if (pid>0) waitpid(pid,nullptr,0);
    denied(pid);
    g_print("PASS %s permissions on main, existing and new threads\n",argv[1]);
}
