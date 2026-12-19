/*
 * Minimal static AArch64 PID 1 wrapper for pixel11-ramboot.img:
 * Forks /drm_log (live 1440x3200 DRM kmsg console), then execs /init.real.
 */
typedef long i64;
#define SIGCHLD 17
#define SYS_exit 93
#define SYS_clone 220
#define SYS_execve 221

static inline i64 sys1(i64 n, i64 a) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0") = a;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8) : "memory");
    return x0;
}
static inline i64 sys3(i64 n, i64 a, i64 b, i64 c) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0") = a;
    register i64 x1 __asm__("x1") = b;
    register i64 x2 __asm__("x2") = c;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
    return x0;
}
static inline i64 sys5(i64 n, i64 a, i64 b, i64 c, i64 d, i64 e) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0") = a;
    register i64 x1 __asm__("x1") = b;
    register i64 x2 __asm__("x2") = c;
    register i64 x3 __asm__("x3") = d;
    register i64 x4 __asm__("x4") = e;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4) : "memory");
    return x0;
}

void c_entry(i64 *sp) {
    i64 argc = sp[0];
    char **argv = (char **)&sp[1];
    char **envp = &argv[argc + 1];

    if (sys5(SYS_clone, SIGCHLD, 0, 0, 0, 0) == 0) {
        char *dargv[] = { "/drm_log", 0 };
        sys3(SYS_execve, (i64)"/drm_log", (i64)dargv, (i64)envp);
        sys1(SYS_exit, 0);
    }
    sys3(SYS_execve, (i64)"/init.real", (i64)argv, (i64)envp);
    sys1(SYS_exit, 1);
}

__attribute__((naked)) void _start(void) {
    __asm__ volatile("mov x0, sp\nbl c_entry\n");
}
