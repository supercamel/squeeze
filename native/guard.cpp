// Linux-only. The filter is irreversible and applies to existing threads
// as well as future GLib worker threads. Keep policy selection in Squirrel.
#include "sq-guard.h"
#include <seccomp.h>
#include <cerrno>
#include <fcntl.h>
#include <sched.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <unistd.h>
#include <memory>
#include <initializer_list>

#if !defined(__aarch64__) && !defined(__x86_64__)
#error "The worker sandbox currently supports Linux arm64 and x86-64"
#endif

namespace {
gboolean failed(GError **error, int code, const char *stage) {
    g_set_error(error,g_quark_from_static_string("squeeze-sandbox"),code,
                "Cannot install worker sandbox (%s): %s",stage,g_strerror(code));
    return FALSE;
}
}

gboolean sq_guard_lockdown(gboolean allow_reads,GError **error) {
    if (!getuid() || !geteuid()) return failed(error,EPERM,"unprivileged account required");
    std::unique_ptr<void,decltype(&seccomp_release)> ctx(seccomp_init(SCMP_ACT_ERRNO(EPERM)),seccomp_release);
    if (!ctx) return failed(error,ENOMEM,"init");
    int rc=seccomp_attr_set(ctx.get(),SCMP_FLTATR_CTL_TSYNC,1);
    if (rc) return failed(error,-rc,"thread synchronization");

    // No exec, new processes, network endpoints, connect, filesystem
    // mutation, asynchronous ring submission or process inspection.
    const char *calls[]={
        "read","write","readv","writev","pread64","lseek","close","close_range",
        "fstat","newfstatat","statx","fcntl","dup","dup2","dup3","flock",
        "poll","ppoll","select","pselect6","epoll_create1","epoll_ctl","epoll_wait",
        "epoll_pwait","epoll_pwait2","eventfd2","timerfd_create","timerfd_settime",
        "timerfd_gettime","pipe","pipe2","restart_syscall",
        "accept","accept4","getsockname","getpeername","getsockopt","setsockopt",
        "sendto","recvfrom","sendmsg","recvmsg","shutdown",
        "brk","munmap","mremap","madvise","mlock","munlock",
        "futex","futex_waitv","set_tid_address","set_robust_list","rseq","membarrier",
        "clock_gettime","clock_getres","clock_nanosleep","nanosleep","gettimeofday","time",
        "rt_sigaction","rt_sigprocmask","rt_sigreturn","rt_sigsuspend","sigaltstack",
        "getpid","getppid","gettid","getuid","geteuid","getgid","getegid","getrandom",
        "getcpu","sched_yield","sched_getaffinity","getrusage","uname","exit","exit_group"
    };
    auto allow=[&](const char *name) {
        int nr=seccomp_syscall_resolve_name(name);
        if (nr<0) return 0; // Optional ABI variants absent on this platform.
        return seccomp_rule_add(ctx.get(),SCMP_ACT_ALLOW,nr,0);
    };
    for (auto name:calls)
        if ((rc=allow(name))) return failed(error,-rc,name);

    if (allow_reads) {
        // Positive flag list. O_RDONLY is zero. Never permit create,
        // truncate, write, append, temporary files or unknown flags.
        constexpr uint64_t flags=O_CLOEXEC|O_NONBLOCK|O_DIRECTORY|O_NOFOLLOW|O_NOCTTY|
                                 O_LARGEFILE|O_PATH|O_DIRECT;
        rc=seccomp_rule_add(ctx.get(),SCMP_ACT_ALLOW,SCMP_SYS(openat),1,
                            SCMP_A2(SCMP_CMP_MASKED_EQ,~flags,0));
        if (rc) return failed(error,-rc,"openat");
        for (auto name:{"getdents64","readlink","readlinkat","getcwd","access","faccessat","faccessat2"})
            if ((rc=allow(name))) return failed(error,-rc,name);
    }
    // Standard pthread creation uses clone3 with a pointer to flags.
    // Ask libc to use the inspectable clone ABI and allow threads only.
    rc=seccomp_rule_add(ctx.get(),SCMP_ACT_ERRNO(ENOSYS),SCMP_SYS(clone3),0);
    if (rc) return failed(error,-rc,"clone3");
    rc=seccomp_rule_add(ctx.get(),SCMP_ACT_ALLOW,SCMP_SYS(clone),1,
                        SCMP_A0(SCMP_CMP_MASKED_EQ,CLONE_THREAD,CLONE_THREAD));
    if (rc) return failed(error,-rc,"threads");
    for (int nr:{SCMP_SYS(mmap),SCMP_SYS(mprotect)}) {
        rc=seccomp_rule_add(ctx.get(),SCMP_ACT_ALLOW,nr,1,
                            SCMP_A2(SCMP_CMP_MASKED_EQ,PROT_EXEC,0));
        if (rc) return failed(error,-rc,"memory");
    }
    // SQGI uses libffi closures for GIO callbacks even in interpreter mode.
    // libffi requests private anonymous executable pages at runtime. Do not
    // extend this exception to file mappings or permission changes.
    rc=seccomp_rule_add(ctx.get(),SCMP_ACT_ALLOW,SCMP_SYS(mmap),2,
                        SCMP_A2(SCMP_CMP_EQ,PROT_READ|PROT_WRITE|PROT_EXEC,0),
                        SCMP_A3(SCMP_CMP_EQ,MAP_PRIVATE|MAP_ANONYMOUS,0));
    if (rc) return failed(error,-rc,"libffi closures");
    if (prctl(PR_SET_DUMPABLE,0,0,0,0)<0) return failed(error,errno,"dumpable");
    if (prctl(PR_SET_NO_NEW_PRIVS,1,0,0,0)<0) return failed(error,errno,"no new privileges");
    rc=seccomp_load(ctx.get());
    if (rc) return failed(error,rc<0?-rc:EPERM,"load");
    return TRUE;
}
