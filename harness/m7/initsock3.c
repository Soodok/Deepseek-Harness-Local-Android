/* R8 桩 v2：为 tombstoned 造 init 风格的三个 ANDROID_SOCKET_* 环境，再 exec 真正的二进制。
 * 三个 socket 名字来自 tombstoned 二进制的 strings：
 *   ANDROID_SOCKET_tombstoned / _crash / _intercept（R87 实测缺任意一个都 getenv NULL → signal 6）
 * ★本桩必须静态编译：它自己不经过 cleaner，真正的 cleaner 边界在它 exec tombstoned 时发生。
 */
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int mk(const char *name, const char *path) {
    int fd = socket(AF_UNIX, SOCK_SEQPACKET, 0);   /* ★seqpacket：stream 会让 crash_dump 报 Protocol wrong type */
    if (fd < 0) { perror("socket"); return -1; }
    unlink(path);
    struct sockaddr_un a;
    memset(&a, 0, sizeof a);
    a.sun_family = AF_UNIX;
    strncpy(a.sun_path, path, sizeof(a.sun_path) - 1);
    if (bind(fd, (struct sockaddr *)&a, sizeof a) < 0) { perror("bind"); return -1; }
    if (listen(fd, 8) < 0) { perror("listen"); return -1; }
    chmod(path, 0666);
    char buf[16];
    snprintf(buf, sizeof buf, "%d", fd);
    setenv(name, buf, 1);
    printf("STUB %s fd=%d path=%s\n", name, fd, path);
    return fd;
}

int main(int argc, char **argv) {
    const char *base = getenv("STUB_BASE") ? getenv("STUB_BASE") : "/tmp";
    char p1[128], p2[128], p3[128];
    snprintf(p1, sizeof p1, "%s/tombstoned.sock", base);
    snprintf(p2, sizeof p2, "%s/tombstoned_crash.sock", base);
    snprintf(p3, sizeof p3, "%s/tombstoned_intercept.sock", base);
    if (mk("ANDROID_SOCKET_tombstoned", p1) < 0) return 1;
    if (mk("ANDROID_SOCKET_tombstoned_crash", p2) < 0) return 1;
    if (mk("ANDROID_SOCKET_tombstoned_intercept", p3) < 0) return 1;
    fflush(stdout);
    if (argc < 2) { fprintf(stderr, "usage: %s <binary> [args...]\n", argv[0]); return 2; }
    execv(argv[1], argv + 1);
    perror("execv");
    return 1;
}