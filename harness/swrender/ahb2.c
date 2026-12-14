/* ahb2 —— 直接链接 libandroid（不经 dlsym），排除指针/符号问题 */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <sys/system_properties.h>
#include <android/hardware_buffer.h>

int main(void){
    printf("STEP1 libandroid linked directly\n"); fflush(stdout);
    AHardwareBuffer_Desc want;
    memset(&want, 0, sizeof(want));
    want.width = 256; want.height = 256; want.layers = 1;
    want.format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM;
    want.usage = AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN | AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN;
    printf("STEP2 sizeof_desc=%zu\n", sizeof(want)); fflush(stdout);
    printf("isSupported=%d\n", (int)AHardwareBuffer_isSupported(&want)); fflush(stdout);

    AHardwareBuffer *buf = NULL;
    int rc = AHardwareBuffer_allocate(&want, &buf);
    printf("STEP3 allocate rc=%d buf=%p\n", rc, (void*)buf); fflush(stdout);
    if (rc != 0 || !buf) { printf("ALLOC_FAILED\nAHB_DONE\n"); return 1; }

    AHardwareBuffer_Desc got;
    memset(&got, 0, sizeof(got));
    AHardwareBuffer_describe(buf, &got);
    printf("describe w=%u h=%u layers=%u format=%u usage=0x%llx stride=%u\n",
           got.width, got.height, got.layers, got.format,
           (unsigned long long)got.usage, got.stride); fflush(stdout);

    void *ptr = NULL;
    int lrc = AHardwareBuffer_lock(buf, AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN, -1, NULL, &ptr);
    printf("STEP4 lock rc=%d ptr=%p\n", lrc, ptr); fflush(stdout);
    if (lrc != 0 || !ptr) { printf("LOCK_FAILED\nAHB_DONE\n"); return 1; }

    unsigned char *p = (unsigned char*)ptr;
    for (unsigned y = 0; y < got.height; y++)
        for (unsigned x = 0; x < got.width; x++) {
            unsigned char *px = p + (size_t)y * got.stride * 4 + (size_t)x * 4;
            px[0] = (unsigned char)(x * 255 / got.width);
            px[1] = (unsigned char)(y * 255 / got.height);
            px[2] = 128; px[3] = 255;
        }
    printf("wrote %u bytes\n", got.height); fflush(stdout);

    unsigned sy = got.height/2, sx = got.width/2;
    unsigned char *c = p + (size_t)sy*got.stride*4 + (size_t)sx*4;
    printf("sample_center=(%d,%d,%d,%d)\n", c[0],c[1],c[2],c[3]); fflush(stdout);
    unsigned char *c2 = p + (size_t)(got.height/4)*got.stride*4 + (size_t)(got.width/4)*4;
    printf("sample_q1=(%d,%d,%d,%d)\n", c2[0],c2[1],c2[2],c2[3]); fflush(stdout);

    AHardwareBuffer_unlock(buf, NULL);
    AHardwareBuffer_release(buf);
    printf("AHB_DONE\n");
    return 0;
}
