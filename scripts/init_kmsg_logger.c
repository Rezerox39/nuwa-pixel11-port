/*
 * Freestanding AArch64 pre-init /dev/kmsg logger for nuwa Slot A bring-up.
 * Runs as /init (PID 1): forks a background kmsg->/cache/slot_a_kmsg.txt
 * logger child, then immediately execve("/init.real", ...) as PID 1.
 */
typedef long i64;
typedef unsigned long u64;

#define AT_FDCWD -100
#define O_RDONLY 0
#define O_WRONLY 1
#define O_CREAT 0100
#define O_TRUNC 01000
#define O_NONBLOCK 04000
#define SIGCHLD 17

#define SYS_mkdirat 34
#define SYS_mount 40
#define SYS_openat 56
#define SYS_close 57
#define SYS_read 63
#define SYS_write 64
#define SYS_fsync 82
#define SYS_exit 93
#define SYS_nanosleep 101
#define SYS_setsid 157
#define SYS_clone 220
#define SYS_execve 221

struct timespec {
    i64 tv_sec;
    i64 tv_nsec;
};

static inline i64 sys0(i64 n) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0");
    __asm__ volatile("svc #0" : "=r"(x0) : "r"(x8) : "memory");
    return x0;
}

static inline i64 sys1(i64 n, i64 a) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0") = a;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8) : "memory");
    return x0;
}

static inline i64 sys2(i64 n, i64 a, i64 b) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0") = a;
    register i64 x1 __asm__("x1") = b;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1) : "memory");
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

static inline i64 sys4(i64 n, i64 a, i64 b, i64 c, i64 d) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0") = a;
    register i64 x1 __asm__("x1") = b;
    register i64 x2 __asm__("x2") = c;
    register i64 x3 __asm__("x3") = d;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory");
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

static void sleep_ms(i64 ms) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (ms % 1000) * 1000000L;
    sys2(SYS_nanosleep, (i64)&ts, 0);
}

static void run_logger(void) {
    sys0(SYS_setsid);
    sys3(SYS_mkdirat, AT_FDCWD, (i64)"/meta_log", 0755);

    /* Wait up to 15s for first_stage_init to populate /dev/block/by-name/metadata (sda17, f2fs) */
    int mounted = 0;
    for (int i = 0; i < 750; i++) {
        if (sys5(SYS_mount, (i64)"/dev/block/by-name/metadata", (i64)"/meta_log", (i64)"f2fs", 0, 0) == 0 ||
            sys5(SYS_mount, (i64)"/dev/block/bootdevice/by-name/metadata", (i64)"/meta_log", (i64)"f2fs", 0, 0) == 0 ||
            sys5(SYS_mount, (i64)"/dev/block/sda17", (i64)"/meta_log", (i64)"f2fs", 0, 0) == 0) {
            mounted = 1;
            break;
        }
        sleep_ms(20);
    }
    if (!mounted) {
        sys1(SYS_exit, 0);
    }

    i64 out_fd = sys4(SYS_openat, AT_FDCWD, (i64)"/meta_log/slot_b_kmsg.txt", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out_fd < 0) {
        sys1(SYS_exit, 0);
    }

    i64 kfd = sys4(SYS_openat, AT_FDCWD, (i64)"/dev/kmsg", O_RDONLY | O_NONBLOCK, 0);
    if (kfd < 0) {
        const char msg[] = "open /dev/kmsg failed\n";
        sys3(SYS_write, out_fd, (i64)msg, sizeof(msg) - 1);
        sys1(SYS_fsync, out_fd);
        sys1(SYS_close, out_fd);
        sys1(SYS_exit, 0);
    }

    char buf[4096];
    for (int ticks = 0; ticks < 6000; ticks++) { /* ~120s max */
        int wrote = 0;
        for (;;) {
            i64 r = sys3(SYS_read, kfd, (i64)buf, sizeof(buf));
            if (r <= 0) break;
            sys3(SYS_write, out_fd, (i64)buf, r);
            wrote = 1;
        }
        if (wrote) {
            sys1(SYS_fsync, out_fd);
        }
        sleep_ms(20);
    }

    sys1(SYS_close, kfd);
    sys1(SYS_close, out_fd);
    sys1(SYS_exit, 0);
}

void c_entry(i64 *sp) {
    i64 argc = sp[0];
    char **argv = (char **)&sp[1];
    char **envp = &argv[argc + 1];

    i64 pid = sys5(SYS_clone, SIGCHLD, 0, 0, 0, 0);
    if (pid == 0) {
        run_logger();
    }

    sys3(SYS_execve, (i64)"/init.real", (i64)argv, (i64)envp);
    sys1(SYS_exit, 1);
}

__attribute__((naked)) void _start(void) {
    __asm__ volatile(
        "mov x0, sp\n"
        "bl c_entry\n"
    );
}
