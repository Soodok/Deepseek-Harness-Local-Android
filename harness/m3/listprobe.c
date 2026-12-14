// listprobe.c —— R163：向 service manager（handle 0）问全量服务列表，
// 打印名字。用来验证 broker 的 listServices 分派与 shim 的 servicemanager 重定向。
//
// 为什么不用 /system/bin/service list：它内部先查 IServiceManager 描述符、
// 再走 AmServiceManager 的多步握手，走 shim 时容易在中间步骤失败；
// 这里直接发 broker 认的 listServices 代码，判据更直接。
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <linux/android/binder.h>

static int fd;

static long transact(uint32_t handle, uint32_t code, uint8_t *r, size_t rcap, size_t *rlen) {
    static uint8_t wbuf[512], rbuf[8192];
    memset(wbuf, 0, sizeof wbuf); memset(rbuf, 0, sizeof rbuf);
    uint32_t cmd = BC_TRANSACTION;
    memcpy(wbuf, &cmd, 4);
    struct binder_transaction_data tr;
    memset(&tr, 0, sizeof tr);
    tr.target.handle = handle;
    tr.code = code;
    tr.data_size = 0;
    tr.data.ptr.buffer = 0;
    memcpy(wbuf + 4, &tr, sizeof tr);
    struct binder_write_read bwr;
    memset(&bwr, 0, sizeof bwr);
    bwr.write_size = 4 + sizeof tr;
    bwr.write_buffer = (binder_uintptr_t)wbuf;
    bwr.read_size = sizeof rbuf;
    bwr.read_buffer = (binder_uintptr_t)rbuf;
    if (ioctl(fd, BINDER_WRITE_READ, &bwr) < 0) { perror("WRITE_READ"); return -1; }
    if (bwr.read_consumed < 4 + sizeof(struct binder_transaction_data)) return -1;
    struct binder_transaction_data rtr;
    memcpy(&rtr, rbuf + 4, sizeof rtr);
    size_t n = rtr.data_size < rcap ? (size_t)rtr.data_size : rcap;
    memcpy(r, rbuf + 4 + sizeof(rtr), n);
    if (rlen) *rlen = n;
    return 0;
}

int main(int argc, char **argv) {
    uint32_t code = argc > 1 ? (uint32_t)strtoul(argv[1], NULL, 0) : 6;
    fd = open("/dev/binder", O_RDWR);
    if (fd < 0) { perror("open /dev/binder"); return 1; }
    uint8_t r[8192]; size_t rn = 0;
    if (transact(0, code, r, sizeof r, &rn) < 0 || rn < 8) { printf("transact failed rn=%zu\n", rn); return 2; }
    int32_t status = 0, cnt = 0;
    memcpy(&status, r, 4); memcpy(&cnt, r + 4, 4);
    printf("status=%d count=%d\n", status, cnt);
    size_t off = 8;
    int shown = 0;
    for (int i = 0; i < cnt && off + 4 <= rn; i++) {
        uint32_t len; memcpy(&len, r + off, 4);
        off += 4;
        char name[128] = {0};
        uint32_t k = 0;
        for (; k < len && k + 1 < 128 && off + 2 <= rn; k++) {
            unsigned ch = (unsigned)(r[off] | (r[off + 1] << 8));
            name[k] = (char)ch;
            off += 2;
        }
        name[k] = 0;
        // String16 在 parcel 里的布局是：int32 字符数 + 字符（每字符 2 字节）
        // + 0x0000 终止符（2 字节）+ 补齐到 4 字节边界。
        // 少跳这两步会让下一个长度读到垃圾（实测第二个条目 len=589824）。
        off += 2;                       // 终止符
        while (off % 4 != 0) off++;     // 对齐
        if (shown < 12) { printf("  [%d] %s\n", i, name); shown++; }
    }
    return 0;
}
