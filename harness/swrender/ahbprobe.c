/* ahbprobe —— 探 AHardwareBuffer 能否在 App 域分配（R192 的可解形式）
 *
 * R192 原判据「SurfaceFlinger 能分配 buffer」在非 root 下做不到：
 * 但「App 能拿到一块 graphic buffer」是另一件事，走 AHardwareBuffer_allocate
 * → libgralloc / GrallocMapper，与 EGL 同一条库链路，可能可用。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <dlfcn.h>
#include <errno.h>

typedef struct AHardwareBuffer AHardwareBuffer;
/* AHardwareBuffer_Desc 真实布局（Android 源码 hardware_buffer.h）：
 *   uint32_t width, height, layers, format;
 *   uint64_t usage;                 ← 这个必须是 64 位，写 32 位会让后面全错位
 *   uint32_t stride;
 *   uint32_t rfu0;
 *   uint64_t rfu2;
 */
typedef struct {
    uint32_t width;
    uint32_t height;
    uint32_t layers;
    uint32_t format;
    uint64_t usage;
    uint32_t stride;
    uint32_t rfu0;
    uint64_t rfu2;
} AHBFmt;

#define AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM 1
#define AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN 0x00000030
#define AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN  0x00000033

int main(void){
    printf("STEP1_start\n"); fflush(stdout);
    void *h = dlopen("/system/lib64/libandroid.so", RTLD_NOW);
    printf("STEP2_dlopen h=%p\n", h); fflush(stdout);
    if (!h) { printf("dlopen_fail %s\n", dlerror()); return 1; }
    printf("STEP3_before_dlsym\n"); fflush(stdout);
    printf("DLOPEN libandroid ok\n");

    int (*pAlloc)(const void*, AHardwareBuffer**) = dlsym(h, "AHardwareBuffer_allocate");
    void (*pDescribe)(AHardwareBuffer*, AHBFmt*) = dlsym(h, "AHardwareBuffer_describe");
    int (*pLock)(AHardwareBuffer*, uint64_t, int32_t, void**) = dlsym(h, "AHardwareBuffer_lock");
    int (*pUnlock)(AHardwareBuffer*, void*) = dlsym(h, "AHardwareBuffer_unlock");
    void (*pRelease)(AHardwareBuffer*) = dlsym(h, "AHardwareBuffer_release");
    int (*pIsSupported)(const void*) = dlsym(h, "AHardwareBuffer_isSupported");

    printf("sym alloc=%p describe=%p lock=%p unlock=%p release=%p isSupported=%p\n",
           pAlloc, pDescribe, pLock, pUnlock, pRelease, pIsSupported);
    printf("STEP4_syms_ok alloc=%p\n", pAlloc); fflush(stdout);
    if (!pAlloc) { printf("NO_ALLOC\nAHB_DONE\n"); return 1; }

    AHBFmt want;
    want.width = 256; want.height = 256; want.layers = 1;
    want.format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM;
    want.usage = AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN | AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN;
    want.stride = 0; want.rfu0 = 0; want.rfu2 = 0;

    printf("STEP5_before_supported\n"); fflush(stdout);
    if (pIsSupported) { printf("isSupported=%d\n", pIsSupported(&want)); fflush(stdout); }
    printf("STEP6_before_allocate\n"); fflush(stdout);

    AHardwareBuffer *buf = NULL;
    int rc = pAlloc(&want, &buf);
    printf("AHardwareBuffer_allocate rc=%d buf=%p (Errno=%d %s)\n", rc, buf, errno, strerror(errno));
    if (rc != 0 || !buf) { printf("ALLOC_FAILED\nAHB_DONE\n"); return 1; }

    AHBFmt got;
    memset(&got, 0, sizeof(got));
    if (pDescribe) pDescribe(buf, &got);
    printf("describe w=%u h=%u layers=%u format=%u usage=0x%llx stride=%u\n",
           got.width, got.height, got.layers, got.format, (unsigned long long)got.usage, got.stride);

    void *ptr = NULL;
    int lrc = pLock(buf, 0x00000033 /*CPU_READ_OFTEN*/, -1, &ptr);
    printf("lock rc=%d ptr=%p\n", lrc, ptr);
    if (lrc != 0 || !ptr) { printf("LOCK_FAILED\nAHB_DONE\n"); return 1; }

    /* 写入渐变，证明这块内存真的可写 */
    unsigned char *p = (unsigned char*)ptr;
    for (unsigned y = 0; y < got.height; y++) {
        for (unsigned x = 0; x < got.width; x++) {
            unsigned char *px = p + (size_t)y * got.stride * 4 + (size_t)x * 4;
            px[0] = (unsigned char)(x * 255 / got.width);
            px[1] = (unsigned char)(y * 255 / got.height);
            px[2] = (unsigned char)128;
            px[3] = 255;
        }
    }
    printf("wrote pixels\n");

    /* 读回采样点 */
    unsigned sy = got.height / 2, sx = got.width / 2;
    unsigned char *c = p + (size_t)sy * got.stride * 4 + (size_t)sx * 4;
    printf("sample_center=(%d,%d,%d,%d)\n", c[0], c[1], c[2], c[3]);
    unsigned char *c2 = p + (size_t)got.height/4 * got.stride * 4 + (size_t)got.width/4 * 4;
    printf("sample_q1=(%d,%d,%d,%d)\n", c2[0], c2[1], c2[2], c2[3]);

    int urc = pUnlock(buf, NULL);
    printf("unlock rc=%d\n", urc);

    if (pRelease) { pRelease(buf); printf("released\n"); }
    printf("AHB_DONE\n");
    return 0;
}
