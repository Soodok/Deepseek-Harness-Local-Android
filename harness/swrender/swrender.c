/* swrender —— 纯软件渲染的最小光栅器（R193/R194）
 *
 * 不依赖 SurfaceFlinger / gralloc / EGL / 任何图形库：
 *   - 自己算像素（渐变背景 + 实心三角形 + 圆形）
 *   - 自己写 PNG（无 zlib 依赖：deflate stored block + 自算 CRC32/adler32）
 *
 * 这样在「非 root + 无 WMS」的 App 域里也能出图，是 M6 的可行替代路径。
 */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include <time.h>

#define W 640
#define H 480

static uint8_t img[H][W][3];

/* ---------- PNG 写出（stored deflate，无需 zlib） ---------- */

static uint32_t crc_table[256];

static void crc_init(void) {
    for (uint32_t n = 0; n < 256; n++) {
        uint32_t c = n;
        for (int k = 0; k < 8; k++)
            c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : (c >> 1);
        crc_table[n] = c;
    }
}

static uint32_t crc32_calc(const uint8_t *buf, size_t len) {
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; i++) c = crc_table[(c ^ buf[i]) & 0xFF] ^ (c >> 8);
    return c ^ 0xFFFFFFFFu;
}

static uint32_t adler32_calc(const uint8_t *buf, size_t len) {
    uint32_t a = 1, b = 0;
    for (size_t i = 0; i < len; i++) { a = (a + buf[i]) % 65521; b = (b + a) % 65521; }
    return (b << 16) | a;
}

static void put32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);  p[3] = (uint8_t)v;
}

static void write_chunk(FILE *f, const char *type, const uint8_t *data, uint32_t len) {
    uint8_t hdr[8];
    put32(hdr, len);
    memcpy(hdr + 4, type, 4);
    fwrite(hdr, 1, 8, f);
    if (len) fwrite(data, 1, len, f);
    /* CRC 覆盖 type + data */
    uint8_t *cat = malloc(4 + len);
    memcpy(cat, type, 4);
    if (len) memcpy(cat + 4, data, len);
    uint32_t c = crc32_calc(cat, 4 + len);
    free(cat);
    uint8_t cbuf[4];
    put32(cbuf, c);
    fwrite(cbuf, 1, 4, f);
}

/* 原始扫描线：每行前加 filter byte 0 */
static uint8_t *build_raw(size_t *out_len) {
    size_t stride = 1 + W * 3;
    size_t total = stride * H;
    uint8_t *raw = malloc(total);
    for (int y = 0; y < H; y++) {
        uint8_t *row = raw + (size_t)y * stride;
        row[0] = 0;                                   /* filter: None */
        memcpy(row + 1, img[y], W * 3);
    }
    *out_len = total;
    return raw;
}

static int write_png(const char *path) {
    size_t rawlen = 0;
    uint8_t *raw = build_raw(&rawlen);

    FILE *f = fopen(path, "wb");
    if (!f) { free(raw); return -1; }

    static const uint8_t sig[8] = {0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A};
    fwrite(sig, 1, 8, f);

    /* IHDR */
    uint8_t ihdr[13];
    put32(ihdr, W); put32(ihdr + 4, H);
    ihdr[8] = 8;    /* bit depth */
    ihdr[9] = 2;    /* color type: RGB */
    ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
    write_chunk(f, "IHDR", ihdr, 13);

    /* zlib stream: 78 01 + stored deflate blocks + adler32 */
    size_t zcap = rawlen + (rawlen / 65535 + 1) * 5 + 16;
    uint8_t *z = malloc(zcap);
    size_t zn = 0;
    z[zn++] = 0x78; z[zn++] = 0x01;
    size_t off = 0;
    while (off < rawlen) {
        size_t chunk = rawlen - off;
        if (chunk > 65535) chunk = 65535;
        int final = (off + chunk >= rawlen);
        z[zn++] = (uint8_t)(final ? 1 : 0);           /* BFINAL + BTYPE=00 */
        z[zn++] = (uint8_t)(chunk & 0xFF);
        z[zn++] = (uint8_t)((chunk >> 8) & 0xFF);
        z[zn++] = (uint8_t)((chunk ^ 0xFFFF) & 0xFF); /* NLEN */
        z[zn++] = (uint8_t)(((chunk ^ 0xFFFF) >> 8) & 0xFF);
        memcpy(z + zn, raw + off, chunk);
        zn += chunk;
        off += chunk;
    }
    uint32_t ad = adler32_calc(raw, rawlen);
    put32(z + zn, ad); zn += 4;

    write_chunk(f, "IDAT", z, (uint32_t)zn);
    write_chunk(f, "IEND", NULL, 0);
    fclose(f);

    free(z);
    free(raw);
    return 0;
}

/* ---------- 光栅化 ---------- */

static void fill_gradient(void) {
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            /* 对角渐变：深蓝 -> 青绿 */
            float t = (float)(x + y) / (float)(W + H);
            img[y][x][0] = (uint8_t)(20 + t * 40);
            img[y][x][1] = (uint8_t)(40 + t * 150);
            img[y][x][2] = (uint8_t)(90 + t * 80);
        }
    }
}

static float cross(float ax, float ay, float bx, float by) { return ax * by - ay * bx; }

static void fill_triangle(float x0, float y0, float x1, float y1, float x2, float y2,
                          uint8_t r, uint8_t g, uint8_t b) {
    int minx = (int)(x0 < x1 ? (x0 < x2 ? x0 : x2) : (x1 < x2 ? x1 : x2));
    int maxx = (int)(x0 > x1 ? (x0 > x2 ? x0 : x2) : (x1 > x2 ? x1 : x2));
    int miny = (int)(y0 < y1 ? (y0 < y2 ? y0 : y2) : (y1 < y2 ? y1 : y2));
    int maxy = (int)(y0 > y1 ? (y0 > y2 ? y0 : y2) : (y1 > y2 ? y1 : y2));
    if (minx < 0) minx = 0; if (miny < 0) miny = 0;
    if (maxx >= W) maxx = W - 1; if (maxy >= H) maxy = H - 1;
    for (int y = miny; y <= maxy; y++) {
        for (int x = minx; x <= maxx; x++) {
            float px = (float)x + 0.5f, py = (float)y + 0.5f;
            float w0 = cross(x1 - x0, y1 - y0, px - x0, py - y0);
            float w1 = cross(x2 - x1, y2 - y1, px - x1, py - y1);
            float w2 = cross(x0 - x2, y0 - y2, px - x2, py - y2);
            if ((w0 >= 0 && w1 >= 0 && w2 >= 0) || (w0 <= 0 && w1 <= 0 && w2 <= 0)) {
                img[y][x][0] = r; img[y][x][1] = g; img[y][x][2] = b;
            }
        }
    }
}

static void fill_circle(float cx, float cy, float rad, uint8_t r, uint8_t g, uint8_t b) {
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            float dx = (float)x + 0.5f - cx, dy = (float)y + 0.5f - cy;
            float d2 = dx * dx + dy * dy;
            if (d2 <= rad * rad) {
                /* 用距离做一点明暗，避免完全平涂 */
                float k = 1.0f - d2 / (rad * rad) * 0.35f;
                img[y][x][0] = (uint8_t)(r * k);
                img[y][x][1] = (uint8_t)(g * k);
                img[y][x][2] = (uint8_t)(b * k);
            }
        }
    }
}

int main(int argc, char **argv) {
    const char *out = (argc > 1) ? argv[1] : "frame.png";

    int64_t t0 = 0;
    struct timespec ts0, ts1;
    clock_gettime(CLOCK_MONOTONIC, &ts0);

    crc_init();
    fill_gradient();
    fill_triangle(120, 340, 320, 90, 520, 340, 240, 240, 250);      /* 主三角 */
    fill_triangle(200, 360, 320, 170, 440, 360, 60, 200, 170);      /* 内三角 */
    fill_circle(320, 260, 46, 255, 190, 90);                        /* 高光圆 */

    clock_gettime(CLOCK_MONOTONIC, &ts1);
    int64_t raster_us = (int64_t)(ts1.tv_sec - ts0.tv_sec) * 1000000LL
                      + (ts1.tv_nsec - ts0.tv_nsec) / 1000LL;

    clock_gettime(CLOCK_MONOTONIC, &ts0);
    int rc = write_png(out);
    clock_gettime(CLOCK_MONOTONIC, &ts1);
    int64_t encode_us = (int64_t)(ts1.tv_sec - ts0.tv_sec) * 1000000LL
                      + (ts1.tv_nsec - ts0.tv_nsec) / 1000LL;

    printf("W=%d H=%d pixels=%d\n", W, H, W * H);
    printf("raster_us=%lld encode_us=%lld total_us=%lld\n",
           (long long)raster_us, (long long)encode_us,
           (long long)(raster_us + encode_us));
    printf("write_rc=%d path=%s\n", rc, out);
    printf("SW_RENDER_DONE\n");
    (void)t0;
    return rc == 0 ? 0 : 1;
}
