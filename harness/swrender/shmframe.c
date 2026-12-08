/* shmframe —— 帧通过匿名共享内存回传（R195）
 *
 * 父进程（模拟「App 宿主」）：
 *   1. 创建 memfd / shm，写入帧头（宽高）+ 像素
 *   2. 把 fd 号通过环境变量传给子进程
 *   3. 子进程（模拟「渲染进程」）直接 mmap 同一块，读取并校验
 *
 * 判据：宿主进程能看到渲染进程写入的像素（双向都验）。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <sys/syscall.h>
#include <fcntl.h>
#include <errno.h>

#define W 160
#define H 120
#define HEADER 16
#define TOTAL (HEADER + W * H * 3)

static void render_into(uint8_t *buf) {
    /* 简单渐变，便于逐像素比对 */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            size_t off = HEADER + ((size_t)y * W + x) * 3;
            buf[off + 0] = (uint8_t)(x * 255 / (W - 1));
            buf[off + 1] = (uint8_t)(y * 255 / (H - 1));
            buf[off + 2] = (uint8_t)((x + y) & 0xFF);
        }
}

int main(void) {
    int fd = (int)syscall(SYS_memfd_create, "dsh_frame", 0);
    if (fd < 0) { printf("memfd_create failed errno=%d\n", errno); return 1; }
    if (ftruncate(fd, TOTAL) != 0) { printf("ftruncate failed\n"); return 1; }

    /* 1) 宿主侧映射并写头 */
    uint8_t *host = mmap(NULL, TOTAL, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (host == MAP_FAILED) { printf("host mmap failed\n"); return 1; }
    uint32_t *hp = (uint32_t *)host;
    hp[0] = W; hp[1] = H; hp[2] = 3; hp[3] = 0;   /* w,h,bpp,flags */
    printf("host_stage=header w=%u h=%u\n", hp[0], hp[1]);

    /* 2) 子进程继承 fd 号，写像素 */
    pid_t pid = fork();
    if (pid == 0) {
        uint8_t *child = mmap(NULL, TOTAL, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (child == MAP_FAILED) { _exit(2); }
        render_into(child);
        printf("child_stage=rendered bytes=%d\n", TOTAL - HEADER);
        msync(child, TOTAL, MS_SYNC);
        _exit(0);
    }
    int st = 0;
    waitpid(pid, &st, 0);
    printf("child_exit=%d\n", WIFEXITED(st) ? WEXITSTATUS(st) : -1);

    /* 3) 宿主侧校验（从自己的映射读，不是从文件） */
    int bad = 0, checked = 0;
    for (int y = 0; y < H; y += 7)
        for (int x = 0; x < W; x += 7) {
            size_t off = HEADER + ((size_t)y * W + x) * 3;
            uint8_t er = (uint8_t)(x * 255 / (W - 1));
            uint8_t eg = (uint8_t)(y * 255 / (H - 1));
            uint8_t eb = (uint8_t)((x + y) & 0xFF);
            checked++;
            if (host[off] != er || host[off+1] != eg || host[off+2] != eb) bad++;
        }
    printf("host_stage=verify checked=%d bad=%d\n", checked, bad);

    /* 4) 反向：宿主写入一个哨兵，子进程再读（证明双向可见） */
    pid_t pid2 = fork();
    if (pid2 == 0) {
        uint8_t *child = mmap(NULL, TOTAL, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        size_t off = HEADER + 5;
        uint8_t s0 = child[off], s1 = child[off+1], s2 = child[off+2];
        printf("child2_stage=read_sentinel %02x %02x %02x\n", s0, s1, s2);
        int ok = (s0 == 0xAA && s1 == 0xBB && s2 == 0xCC);
        _exit(ok ? 0 : 3);
    }
    host[HEADER + 5] = 0xAA; host[HEADER + 6] = 0xBB; host[HEADER + 7] = 0xCC;
    msync(host, TOTAL, MS_SYNC);
    int st2 = 0;
    waitpid(pid2, &st2, 0);
    printf("sentinel_reverse_exit=%d\n", WIFEXITED(st2) ? WEXITSTATUS(st2) : -1);

    printf("total_bytes=%d\n", TOTAL);
    printf("SHMFRAME_DONE\n");
    munmap(host, TOTAL);
    close(fd);

    if (bad == 0 && checked > 100 && WIFEXITED(st2) && WEXITSTATUS(st2) == 0) return 0;
    return 1;
}
