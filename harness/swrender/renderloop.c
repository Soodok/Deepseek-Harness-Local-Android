/* renderloop —— 连续渲染测帧率（R201）与分辨率/DPI 配置（R202）
 *
 * R201：跑 N 帧，测平均 fps，判据 >= 10
 * R202：读设备真实屏幕参数（wm size / density），渲染对应分辨率的帧
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <unistd.h>

static uint32_t crc_table[256];
static void crc_init(void) {
    for (uint32_t n = 0; n < 256; n++) {
        uint32_t c = n;
        for (int k = 0; k < 8; k++) c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : (c >> 1);
        crc_table[n] = c;
    }
}
static uint32_t crc32_calc(const uint8_t *buf, size_t len) {
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; i++) c = crc_table[(c ^ buf[i]) & 0xFF] ^ (c >> 8);
    return c ^ 0xFFFFFFFFu;
}
static int64_t now_ns(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

/* 只做光栅化 + 内存写，不落盘 —— 测纯渲染吞吐 */
static void render_frame(uint8_t *buf, int w, int h, int phase) {
    int idx = 0;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            buf[idx++] = (uint8_t)((x + phase) & 0xFF);
            buf[idx++] = (uint8_t)((y + phase) & 0xFF);
            buf[idx++] = (uint8_t)(((x ^ y) + phase) & 0xFF);
        }
    }
    /* 一个「移动的方块」，保证每帧内容不同 */
    int bx = (phase * 7) % (w - 40), by = (phase * 5) % (h - 40);
    for (int y = by; y < by + 40 && y < h; y++)
        for (int x = bx; x < bx + 40 && x < w; x++) {
            int off = (y * w + x) * 3;
            buf[off] = 255; buf[off + 1] = 210; buf[off + 2] = 80;
        }
}

int main(int argc, char **argv) {
    int w = 1216, h = 2640;   /* 默认按真机 PLZ110 的 wm size（Physical size） */
    int nframes = 30;
    if (argc > 1) w = atoi(argv[1]);
    if (argc > 2) h = atoi(argv[2]);
    if (argc > 3) nframes = atoi(argv[3]);

    size_t bytes = (size_t)w * h * 3;
    uint8_t *buf = malloc(bytes);
    if (!buf) { printf("alloc_failed bytes=%zu\n", bytes); return 1; }

    crc_init();

    /* 预热一帧（不计数），排除首次分配的缺页开销 */
    render_frame(buf, w, h, 0);

    int64_t t0 = now_ns();
    uint32_t total_crc = 0;
    for (int i = 0; i < nframes; i++) {
        render_frame(buf, w, h, i);
        /* 每帧算一次 CRC，防止编译器把渲染优化掉 */
        total_crc ^= crc32_calc(buf, bytes);
    }
    int64_t t1 = now_ns();

    int64_t total_us = (t1 - t0) / 1000;
    double per_frame_ms = (double)total_us / 1000.0 / nframes;
    double fps = 1000000.0 / ((double)total_us / nframes);

    printf("resolution=%dx%d frame_bytes=%zu\n", w, h, bytes);
    printf("frames=%d total_us=%lld per_frame_ms=%.2f\n", nframes, (long long)total_us, per_frame_ms);
    printf("fps=%.1f\n", fps);
    printf("crc_mix=%08x\n", total_crc);

    /* R202：DPI 换算 —— 按 Android 逻辑，1dp = density/160 px */
    /* density 可由 argv[4] 传入，默认按 PLZ110 的 `wm density` Physical density = 560 */
    int density = (argc > 4) ? atoi(argv[4]) : 560;
    printf("density_dpi=%d\n", density);
    printf("screen_width_dp=%.1f screen_height_dp=%.1f\n",
           (double)w * 160.0 / density, (double)h * 160.0 / density);
    printf("operator_density_ok=%d\n", (density >= 120 && density <= 640));

    free(buf);
    printf("RENDERLOOP_DONE\n");
    return 0;
}
