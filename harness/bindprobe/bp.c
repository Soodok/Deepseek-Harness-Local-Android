#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <errno.h>
#include <stddef.h>

int main(void) {
    const char *paths[] = {
        "/data/local/tmp/bpx/a.sock",
        "/data/local/tmp/bpx/b.sock",
    };
    for (int i = 0; i < 2; i++) {
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) { printf("socket fd fail errno=%d (%s)\n", errno, strerror(errno)); continue; }
        struct sockaddr_un sa;
        memset(&sa, 0, sizeof(sa));
        sa.sun_family = AF_UNIX;
        strncpy(sa.sun_path, paths[i], sizeof(sa.sun_path) - 1);
        unlink(paths[i]);
        int rc = bind(fd, (struct sockaddr *)&sa, sizeof(sa));
        printf("bind %s rc=%d errno=%d (%s)\n", paths[i], rc, rc ? errno : 0, rc ? strerror(errno) : "ok");
        if (rc == 0) {
            int lr = listen(fd, 4);
            printf("  listen rc=%d\n", lr);
        }
        close(fd);
    }
    /* 抽象命名空间 */
    int fd2 = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un sa2;
    memset(&sa2, 0, sizeof(sa2));
    sa2.sun_family = AF_UNIX;
    strcpy(sa2.sun_path, "@dsh.bp.test");
    int rc2 = bind(fd2, (struct sockaddr *)&sa2, sizeof(sa2));
    printf("bind abstract rc=%d errno=%d (%s)\n", rc2, rc2 ? errno : 0, rc2 ? strerror(errno) : "ok");
    close(fd2);
    printf("BINDPROBE_DONE\n");
    return 0;
}
