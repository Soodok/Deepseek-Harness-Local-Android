/* R125：切域后 exec，用来验证 ART 在 untrusted_app 域能否跑。
 * 用法： setconexec <context> <program> [args...]
 * 切域失败就打印错误并退出，不硬跑。
 */
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <errno.h>

static int set_ctx(const char *ctx) {
    int fd = open("/proc/self/attr/current", O_WRONLY);
    if (fd < 0) return -1;
    ssize_t n = write(fd, ctx, strlen(ctx));
    close(fd);
    return n > 0 ? 0 : -1;
}

int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "usage: %s <ctx> <prog> [args]\n", argv[0]); return 2; }
    if (set_ctx(argv[1]) != 0) {
        fprintf(stderr, "SETCON FAIL errno=%d (%s)\n", errno, strerror(errno));
        return 3;
    }
    char buf[256] = {0};
    int f = open("/proc/self/attr/current", O_RDONLY);
    if (f >= 0) { ssize_t n = read(f, buf, sizeof buf - 1); if (n > 0) buf[n] = 0; close(f); }
    fprintf(stderr, "CTX NOW=[%s]\n", buf);
    execv(argv[2], argv + 2);
    fprintf(stderr, "EXEC FAIL errno=%d (%s)\n", errno, strerror(errno));
    return 4;
}
