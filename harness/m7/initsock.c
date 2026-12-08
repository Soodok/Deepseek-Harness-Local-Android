/* R8 桩：为 tombstoned 造 init 风格的 ANDROID_SOCKET_* 环境，再 exec 真正的二进制。
 * 背景：tombstoned 从 init 接管的是一个监听中的 unix socket，fd 号由
 *   ANDROID_SOCKET_tombstoned 告诉它。没有这个环境变量时它 main 里直接
 *   fatal（实测 F tombstoned: failed to get socket from init: Success + signal 6）。
 */
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *path = getenv("STUB_PATH") ? getenv("STUB_PATH") : "/tmp/tombstoned.sock";
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) { perror("socket"); return 1; }
    unlink(path);
    struct sockaddr_un a;
    memset(&a, 0, sizeof a);
    a.sun_family = AF_UNIX;
    strncpy(a.sun_path, path, sizeof(a.sun_path) - 1);
    if (bind(fd, (struct sockaddr *)&a, sizeof a) < 0) { perror("bind"); return 1; }
    if (listen(fd, 8) < 0) { perror("listen"); return 1; }
    chmod(path, 0666);
    char buf[16];
    snprintf(buf, sizeof buf, "%d", fd);
    setenv("ANDROID_SOCKET_tombstoned", buf, 1);
    printf("STUB ready fd=%d path=%s\n", fd, path);
    fflush(stdout);
    if (argc < 2) { fprintf(stderr, "usage: %s <binary> [args...]\n", argv[0]); return 2; }
    execv(argv[1], argv + 1);
    perror("execv");
    return 1;
}
