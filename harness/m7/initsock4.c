/* R8 端到端：静态桩为 bionic 服务造 init 风格 socket，再 exec 它。
 * ★桩必须静态（自己不跨 cleaner 边界）；目标必须动态 bionic（这一跳才跨）。
 */
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *base = getenv("STUB_BASE") ? getenv("STUB_BASE") : "/tmp";
    const char *nm = getenv("STUB_NAME") ? getenv("STUB_NAME") : "dshprobe";
    char path[160], env[96];
    snprintf(path, sizeof path, "%s/%s.sock", base, nm);
    snprintf(env, sizeof env, "ANDROID_SOCKET_%s", nm);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) { perror("socket"); return 1; }
    unlink(path);
    struct sockaddr_un a; memset(&a, 0, sizeof a);
    a.sun_family = AF_UNIX;
    strncpy(a.sun_path, path, sizeof(a.sun_path) - 1);
    if (bind(fd, (struct sockaddr *)&a, sizeof a) < 0) { perror("bind"); return 1; }
    if (listen(fd, 8) < 0) { perror("listen"); return 1; }
    chmod(path, 0666);
    char b[16]; snprintf(b, sizeof b, "%d", fd);
    setenv(env, b, 1);
    printf("STUB %s=%s path=%s\n", env, b, path);
    fflush(stdout);
    if (argc < 2) { fprintf(stderr, "usage: %s <prog> [args]\n", argv[0]); return 2; }
    execv(argv[1], argv + 1);
    perror("execv");
    return 1;
}