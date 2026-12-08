/* R125 探针：直接调 SELinux 的 setcon，验证能不能切到 untrusted_app 域。
 * bionic 不导出 setcon 符号（它只在 libselinux 里有），所以这里直接读
 * /proc/self/attr/current 写入上下文字符串 —— 这是 setcon 的底层做法。
 */
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <errno.h>

static int write_ctx(const char *path, const char *ctx) {
    int fd = open(path, O_WRONLY);
    if (fd < 0) return -1;
    ssize_t n = write(fd, ctx, strlen(ctx));
    int e = errno;
    close(fd);
    errno = e;
    return n > 0 ? 0 : -1;
}

int main(int argc, char **argv) {
    char buf[256] = {0};
    int f = open("/proc/self/attr/current", O_RDONLY);
    if (f >= 0) { ssize_t n = read(f, buf, sizeof buf - 1); if (n > 0) buf[n] = 0; close(f); }
    printf("BEFORE=[%s]\n", buf);
    const char *want = argc > 1 ? argv[1] : "u:r:untrusted_app:s0:c100,c256,c512,c768";
    int rc = write_ctx("/proc/self/attr/current", want);
    printf("SETCON r=%d rc=%d errno=%d (%s)\n", 0, rc, errno, rc ? strerror(errno) : "ok");
    memset(buf, 0, sizeof buf);
    f = open("/proc/self/attr/current", O_RDONLY);
    if (f >= 0) { ssize_t n = read(f, buf, sizeof buf - 1); if (n > 0) buf[n] = 0; close(f); }
    printf("AFTER=[%s]\n", buf);
    return 0;
}
