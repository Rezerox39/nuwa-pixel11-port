/*
 * Static AArch64 DRM dumb-buffer console logger (Project Silicium / HackiOS style)
 * Opens /dev/dri/card0, allocates a 1440x3200 XRGB8888 dumb buffer, sets CRTC,
 * and renders live /dev/kmsg + status lines onto the nuwa display.
 *
 * Pure freestanding Linux syscalls + DRM ioctls (zero libc required).
 */
#include <stdint.h>
#include <linux/ioctl.h>

typedef long i64;
typedef unsigned long u64;
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;

#define AT_FDCWD -100
#define O_RDONLY 0
#define O_WRONLY 1
#define O_RDWR 2
#define O_CREAT 0100
#define O_TRUNC 01000
#define O_NONBLOCK 04000

#define PROT_READ 1
#define PROT_WRITE 2
#define MAP_SHARED 1

#define SYS_ioctl 29
#define SYS_mkdirat 34
#define SYS_mount 40
#define SYS_faccessat 48
#define SYS_openat 56
#define SYS_close 57
#define SYS_read 63
#define SYS_write 64
#define SYS_fsync 82
#define SYS_exit 93
#define SYS_nanosleep 101
#define SYS_munmap 215
#define SYS_mmap 222

/* Minimal DRM UAPI structs (exact Linux ABI) */
struct drm_mode_card_res {
    u64 fb_id_ptr;
    u64 crtc_id_ptr;
    u64 connector_id_ptr;
    u64 encoder_id_ptr;
    u32 count_fbs;
    u32 count_crtcs;
    u32 count_connectors;
    u32 count_encoders;
    u32 min_width, max_width;
    u32 min_height, max_height;
};

struct drm_mode_modeinfo {
    u32 clock;
    u16 hdisplay, hsync_start, hsync_end, htotal, hskew;
    u16 vdisplay, vsync_start, vsync_end, vtotal, vscan;
    u32 vrefresh;
    u32 flags;
    u32 type;
    char name[32];
};

struct drm_mode_get_connector {
    u64 encoders_ptr;
    u64 modes_ptr;
    u64 props_ptr;
    u64 prop_values_ptr;
    u32 count_modes;
    u32 count_props;
    u32 count_encoders;
    u32 encoder_id;
    u32 connector_id;
    u32 connector_type;
    u32 connector_type_id;
    u32 connection;
    u32 mm_width, mm_height;
    u32 subpixel;
    u32 pad;
};

struct drm_mode_get_encoder {
    u32 encoder_id;
    u32 encoder_type;
    u32 crtc_id;
    u32 possible_crtcs;
    u32 possible_clones;
};

struct drm_mode_create_dumb {
    u32 height;
    u32 width;
    u32 bpp;
    u32 flags;
    u32 handle;
    u32 pitch;
    u64 size;
};

struct drm_mode_map_dumb {
    u32 handle;
    u32 pad;
    u64 offset;
};

struct drm_mode_fb_cmd {
    u32 fb_id;
    u32 width;
    u32 height;
    u32 pitch;
    u32 bpp;
    u32 depth;
    u32 handle;
};

struct drm_mode_crtc {
    u64 set_connectors_ptr;
    u32 count_connectors;
    u32 crtc_id;
    u32 fb_id;
    u32 x, y;
    u32 gamma_size;
    u32 mode_valid;
    struct drm_mode_modeinfo mode;
};

#define DRM_IOCTL_BASE 'd'
#define DRM_IOWR(nr, type) _IOWR(DRM_IOCTL_BASE, nr, type)
#define DRM_IOCTL_SET_MASTER        _IO(DRM_IOCTL_BASE, 0x1e)
#define DRM_IOCTL_DROP_MASTER       _IO(DRM_IOCTL_BASE, 0x1f)
#define DRM_IOCTL_MODE_GETRESOURCES DRM_IOWR(0xA0, struct drm_mode_card_res)
#define DRM_IOCTL_MODE_GETENCODER   DRM_IOWR(0xA6, struct drm_mode_get_encoder)
#define DRM_IOCTL_MODE_GETCONNECTOR DRM_IOWR(0xA7, struct drm_mode_get_connector)
#define DRM_IOCTL_MODE_ADDFB        DRM_IOWR(0xAE, struct drm_mode_fb_cmd)
#define DRM_IOCTL_MODE_SETCRTC      DRM_IOWR(0xA2, struct drm_mode_crtc)
#define DRM_IOCTL_MODE_CREATE_DUMB  DRM_IOWR(0xB2, struct drm_mode_create_dumb)
#define DRM_IOCTL_MODE_MAP_DUMB     DRM_IOWR(0xB3, struct drm_mode_map_dumb)

struct timespec { i64 tv_sec; i64 tv_nsec; };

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
static inline i64 sys6(i64 n, i64 a, i64 b, i64 c, i64 d, i64 e, i64 f) {
    register i64 x8 __asm__("x8") = n;
    register i64 x0 __asm__("x0") = a;
    register i64 x1 __asm__("x1") = b;
    register i64 x2 __asm__("x2") = c;
    register i64 x3 __asm__("x3") = d;
    register i64 x4 __asm__("x4") = e;
    register i64 x5 __asm__("x5") = f;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory");
    return x0;
}

static void sleep_ms(i64 ms) {
    struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };
    sys2(SYS_nanosleep, (i64)&ts, 0);
}

void *memset(void *p, int c, u64 n) {
    u8 *b = (u8 *)p;
    for (u64 i = 0; i < n; i++) b[i] = (u8)c;
    return p;
}

static void zmem(void *p, u64 n) {
    memset(p, 0, n);
}

/* Compact 5x7 ASCII font (printable 0x20..0x7E) scaled 2x -> 10x14 + spacing */
static const u8 font5x7[95][5] = {
    {0x00,0x00,0x00,0x00,0x00},{0x00,0x00,0x5F,0x00,0x00},{0x00,0x07,0x00,0x07,0x00},{0x14,0x7F,0x14,0x7F,0x14},
    {0x24,0x2A,0x7F,0x2A,0x12},{0x23,0x13,0x08,0x64,0x62},{0x36,0x49,0x55,0x22,0x50},{0x00,0x05,0x03,0x00,0x00},
    {0x00,0x1C,0x22,0x41,0x00},{0x00,0x41,0x22,0x1C,0x00},{0x14,0x08,0x3E,0x08,0x14},{0x08,0x08,0x3E,0x08,0x08},
    {0x00,0x50,0x30,0x00,0x00},{0x08,0x08,0x08,0x08,0x08},{0x00,0x60,0x60,0x00,0x00},{0x20,0x10,0x08,0x04,0x02},
    {0x3E,0x51,0x49,0x45,0x3E},{0x00,0x42,0x7F,0x40,0x00},{0x42,0x61,0x51,0x49,0x46},{0x21,0x41,0x45,0x4B,0x31},
    {0x18,0x14,0x12,0x7F,0x10},{0x27,0x45,0x45,0x45,0x39},{0x3C,0x4A,0x49,0x49,0x30},{0x01,0x71,0x09,0x05,0x03},
    {0x36,0x49,0x49,0x49,0x36},{0x06,0x49,0x49,0x29,0x1E},{0x00,0x36,0x36,0x00,0x00},{0x00,0x56,0x36,0x00,0x00},
    {0x08,0x14,0x22,0x41,0x00},{0x14,0x14,0x14,0x14,0x14},{0x00,0x41,0x22,0x14,0x08},{0x02,0x01,0x51,0x09,0x06},
    {0x32,0x49,0x79,0x41,0x3E},{0x7E,0x11,0x11,0x11,0x7E},{0x7F,0x49,0x49,0x49,0x36},{0x3E,0x41,0x41,0x41,0x22},
    {0x7F,0x41,0x41,0x22,0x1C},{0x7F,0x49,0x49,0x49,0x41},{0x7F,0x09,0x09,0x09,0x01},{0x3E,0x41,0x49,0x49,0x7A},
    {0x7F,0x08,0x08,0x08,0x7F},{0x00,0x41,0x7F,0x41,0x00},{0x20,0x40,0x41,0x3F,0x01},{0x7F,0x08,0x14,0x22,0x41},
    {0x7F,0x40,0x40,0x40,0x40},{0x7F,0x02,0x0C,0x02,0x7F},{0x7F,0x04,0x08,0x10,0x7F},{0x3E,0x41,0x41,0x41,0x3E},
    {0x7F,0x09,0x09,0x09,0x06},{0x3E,0x41,0x51,0x21,0x5E},{0x7F,0x09,0x19,0x29,0x46},{0x46,0x49,0x49,0x49,0x31},
    {0x01,0x01,0x7F,0x01,0x01},{0x3F,0x40,0x40,0x40,0x3F},{0x1F,0x20,0x40,0x20,0x1F},{0x3F,0x40,0x38,0x40,0x3F},
    {0x63,0x14,0x08,0x14,0x63},{0x07,0x08,0x70,0x08,0x07},{0x61,0x51,0x49,0x45,0x43},{0x00,0x7F,0x41,0x41,0x00},
    {0x02,0x04,0x08,0x10,0x20},{0x00,0x41,0x41,0x7F,0x00},{0x04,0x02,0x01,0x02,0x04},{0x40,0x40,0x40,0x40,0x40},
    {0x00,0x01,0x02,0x04,0x00},{0x20,0x54,0x54,0x54,0x78},{0x7F,0x48,0x44,0x44,0x38},{0x38,0x44,0x44,0x44,0x20},
    {0x38,0x44,0x44,0x48,0x7F},{0x38,0x54,0x54,0x54,0x18},{0x08,0x7E,0x09,0x01,0x02},{0x0C,0x52,0x52,0x52,0x3E},
    {0x7F,0x08,0x04,0x04,0x78},{0x00,0x44,0x7D,0x40,0x00},{0x20,0x40,0x44,0x3D,0x00},{0x7F,0x10,0x28,0x44,0x00},
    {0x00,0x41,0x7F,0x40,0x00},{0x7C,0x04,0x18,0x04,0x78},{0x7C,0x08,0x04,0x04,0x78},{0x38,0x44,0x44,0x44,0x38},
    {0x7C,0x14,0x14,0x14,0x08},{0x08,0x14,0x14,0x18,0x7C},{0x7C,0x08,0x04,0x04,0x08},{0x48,0x54,0x54,0x54,0x20},
    {0x04,0x3F,0x44,0x40,0x20},{0x3C,0x40,0x40,0x20,0x7C},{0x1C,0x20,0x40,0x20,0x1C},{0x3C,0x40,0x30,0x40,0x3C},
    {0x44,0x28,0x10,0x28,0x44},{0x0C,0x50,0x50,0x50,0x3C},{0x44,0x64,0x54,0x4C,0x44},{0x00,0x08,0x36,0x41,0x00},
    {0x00,0x00,0x7F,0x00,0x00},{0x00,0x41,0x36,0x08,0x00},{0x10,0x08,0x08,0x10,0x08},
};

static u8 *g_fb = 0;
static u64 g_fb_size = 0;
static int g_drm_fd = -1;
static u32 g_w = 1440, g_h = 3200, g_pitch = 0;
static u32 g_cur_x = 16, g_cur_y = 64;

static void fb_clear(void) {
    if (!g_fb) return;
    zmem(g_fb, (u64)g_pitch * g_h);
    g_cur_x = 16;
    g_cur_y = 64;
}

static void fb_draw_char(char ch, u32 color) {
    if (!g_fb) return;
    if (ch == '\r') return;
    if (ch == '\n') {
        g_cur_x = 16;
        g_cur_y += 18;
        if (g_cur_y + 20 >= g_h) fb_clear();
        return;
    }
    if (ch < 32 || ch > 126) ch = '.';
    const u8 *glyph = font5x7[(u8)ch - 32];
    const u32 scale = 2;
    if (g_cur_x + 12 >= g_w) {
        g_cur_x = 16;
        g_cur_y += 18;
        if (g_cur_y + 20 >= g_h) fb_clear();
    }
    for (u32 col = 0; col < 5; col++) {
        u8 bits = glyph[col];
        for (u32 row = 0; row < 7; row++) {
            if (bits & (1u << row)) {
                for (u32 sy = 0; sy < scale; sy++) {
                    u32 *px = (u32 *)(g_fb + (u64)(g_cur_y + row * scale + sy) * g_pitch);
                    for (u32 sx = 0; sx < scale; sx++) {
                        px[g_cur_x + col * scale + sx] = color;
                    }
                }
            }
        }
    }
    g_cur_x += 12;
}

static void fb_print(const char *s, u32 color) {
    while (*s) fb_draw_char(*s++, color);
}

static int init_drm(void) {
    int fd = -1;
    for (int i = 0; i < 1500; i++) { /* wait up to 30s for vendor_dlkm msm_drm.ko */
        fd = (int)sys4(SYS_openat, AT_FDCWD, (i64)"/dev/dri/card0", O_RDWR, 0);
        if (fd >= 0) break;
        sleep_ms(20);
    }
    if (fd < 0) return -1;

    sys3(SYS_ioctl, fd, DRM_IOCTL_SET_MASTER, 0);

    u32 crtcs[16], conns[16];
    struct drm_mode_card_res res;
    zmem(&res, sizeof(res));
    res.crtc_id_ptr = (u64)crtcs;
    res.connector_id_ptr = (u64)conns;
    res.count_crtcs = 16;
    res.count_connectors = 16;
    if (sys3(SYS_ioctl, fd, DRM_IOCTL_MODE_GETRESOURCES, (i64)&res) < 0 || res.count_connectors == 0) {
        return -1;
    }

    u32 chosen_conn = 0, chosen_crtc = 0;
    struct drm_mode_modeinfo mode;
    zmem(&mode, sizeof(mode));

    for (u32 i = 0; i < res.count_connectors && i < 16; i++) {
        struct drm_mode_get_connector conn;
        struct drm_mode_modeinfo modes[32];
        zmem(&conn, sizeof(conn));
        conn.connector_id = conns[i];
        conn.modes_ptr = (u64)modes;
        conn.count_modes = 32;
        if (sys3(SYS_ioctl, fd, DRM_IOCTL_MODE_GETCONNECTOR, (i64)&conn) < 0) continue;
        if (conn.connection == 1 && conn.count_modes > 0) {
            chosen_conn = conn.connector_id;
            mode = modes[0];
            if (conn.encoder_id) {
                struct drm_mode_get_encoder enc;
                zmem(&enc, sizeof(enc));
                enc.encoder_id = conn.encoder_id;
                if (sys3(SYS_ioctl, fd, DRM_IOCTL_MODE_GETENCODER, (i64)&enc) == 0 && enc.crtc_id) {
                    chosen_crtc = enc.crtc_id;
                }
            }
            break;
        }
    }
    if (!chosen_conn) return -1;
    if (!chosen_crtc && res.count_crtcs > 0) chosen_crtc = crtcs[0];

    struct drm_mode_create_dumb cd;
    zmem(&cd, sizeof(cd));
    cd.width = mode.hdisplay ? mode.hdisplay : 1440;
    cd.height = mode.vdisplay ? mode.vdisplay : 3200;
    cd.bpp = 32;
    if (sys3(SYS_ioctl, fd, DRM_IOCTL_MODE_CREATE_DUMB, (i64)&cd) < 0) return -1;

    struct drm_mode_fb_cmd fb;
    zmem(&fb, sizeof(fb));
    fb.width = cd.width;
    fb.height = cd.height;
    fb.pitch = cd.pitch;
    fb.bpp = 32;
    fb.depth = 24;
    fb.handle = cd.handle;
    if (sys3(SYS_ioctl, fd, DRM_IOCTL_MODE_ADDFB, (i64)&fb) < 0) return -1;

    struct drm_mode_map_dumb md;
    zmem(&md, sizeof(md));
    md.handle = cd.handle;
    if (sys3(SYS_ioctl, fd, DRM_IOCTL_MODE_MAP_DUMB, (i64)&md) < 0) return -1;

    i64 map = sys6(SYS_mmap, 0, cd.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, md.offset);
    if (map < 0 && map > -4096) return -1;

    struct drm_mode_crtc crtc;
    zmem(&crtc, sizeof(crtc));
    crtc.set_connectors_ptr = (u64)&chosen_conn;
    crtc.count_connectors = 1;
    crtc.crtc_id = chosen_crtc;
    crtc.fb_id = fb.fb_id;
    crtc.mode_valid = 1;
    crtc.mode = mode;
    if (sys3(SYS_ioctl, fd, DRM_IOCTL_MODE_SETCRTC, (i64)&crtc) < 0) return -1;

    g_drm_fd = fd;
    g_fb = (u8 *)map;
    g_fb_size = cd.size;
    g_w = cd.width;
    g_h = cd.height;
    g_pitch = cd.pitch;
    fb_clear();
    return 0;
}

static void release_drm_master(void) {
    if (g_drm_fd >= 0) {
        fb_print("\n[drm_log] Handoff to SurfaceFlinger (DROP_MASTER)\n", 0x0000FF7F);
        sys3(SYS_ioctl, g_drm_fd, DRM_IOCTL_DROP_MASTER, 0);
        if (g_fb && g_fb_size) {
            sys2(SYS_munmap, (i64)g_fb, (i64)g_fb_size);
        }
        sys1(SYS_close, g_drm_fd);
        g_fb = 0;
        g_fb_size = 0;
        g_drm_fd = -1;
    }
}

void c_entry(void) {
    /* Mount /metadata (/dev/block/by-name/metadata -> sda17, f2fs, unencrypted) */
    sys3(SYS_mkdirat, AT_FDCWD, (i64)"/meta_log", 0755);
    int meta_ok = 0;
    for (int i = 0; i < 300; i++) {
        if (sys5(SYS_mount, (i64)"/dev/block/by-name/metadata", (i64)"/meta_log", (i64)"f2fs", 0, 0) == 0 ||
            sys5(SYS_mount, (i64)"/dev/block/bootdevice/by-name/metadata", (i64)"/meta_log", (i64)"f2fs", 0, 0) == 0 ||
            sys5(SYS_mount, (i64)"/dev/block/sda17", (i64)"/meta_log", (i64)"f2fs", 0, 0) == 0) {
            meta_ok = 1;
            break;
        }
        sleep_ms(20);
    }
    i64 log_fd = meta_ok ? sys4(SYS_openat, AT_FDCWD, (i64)"/meta_log/ramboot.log", O_WRONLY | O_CREAT | O_TRUNC, 0644) : -1;

    if (init_drm() == 0) {
        fb_print("[nuwa-pixel11-ramboot] DRM console active (card0-DSI-1)\n", 0x0000FF7F);
        fb_print("[nuwa-pixel11-ramboot] Waiting for SurfaceFlinger...\n", 0x00888888);
    } else if (log_fd >= 0) {
        const char e[] = "[drm_log] init_drm() failed/timed out waiting for /dev/dri/card0\n";
        sys3(SYS_write, log_fd, (i64)e, sizeof(e) - 1);
        sys1(SYS_fsync, log_fd);
    }

    i64 kfd = sys4(SYS_openat, AT_FDCWD, (i64)"/dev/kmsg", O_RDONLY | O_NONBLOCK, 0);
    char buf[2048];
    for (int ticks = 0; ticks < 6000; ticks++) {
        /* Release DRM master when userspace (lmkd/adbd/zygote) starts or after 20s */
        if (g_drm_fd >= 0 && (
            ticks >= 1000 ||
            sys4(SYS_faccessat, AT_FDCWD, (i64)"/dev/socket/lmkd", 0, 0) == 0 ||
            sys4(SYS_faccessat, AT_FDCWD, (i64)"/dev/socket/adbd", 0, 0) == 0 ||
            sys4(SYS_faccessat, AT_FDCWD, (i64)"/dev/socket/zygote", 0, 0) == 0)) {
            if (log_fd >= 0) {
                const char h[] = "[drm_log] Userspace started -> DROP_MASTER\n";
                sys3(SYS_write, log_fd, (i64)h, sizeof(h) - 1);
                sys1(SYS_fsync, log_fd);
            }
            release_drm_master();
        }

        int any = 0;
        if (kfd >= 0) {
            for (;;) {
                i64 r = sys3(SYS_read, kfd, (i64)buf, sizeof(buf) - 1);
                if (r <= 0) break;
                buf[r] = 0;
                any = 1;
                if (log_fd >= 0) sys3(SYS_write, log_fd, (i64)buf, r);
                if (g_fb) {
                    char *msg = buf;
                    for (i64 j = 0; j < r; j++) {
                        if (buf[j] == ';') { msg = &buf[j + 1]; break; }
                    }
                    fb_print(msg, 0x00E0E0E0);
                }
            }
        }
        if (any && log_fd >= 0) sys1(SYS_fsync, log_fd);
        sleep_ms(20);
    }
    release_drm_master();
    sys1(SYS_exit, 0);
}

__attribute__((naked)) void _start(void) {
    __asm__ volatile("bl c_entry\n");
}
