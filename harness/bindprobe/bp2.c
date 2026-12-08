#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <errno.h>
#include <stddef.h>

static void try_path(const char *p, int abstract) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) { printf("  socket() fail errno=%d\n", errno); return; }
    struct sockaddr_un sa;
    memset(&sa, 0, sizeof(sa));
    sa.sun_family = AF_UNIX;
    if (abstract) {
        strcpy(sa.sun_path, p);
    } else {
        strncpy(sa.sun_path, p, sizeof(sa.sun_path) - 1);
        unlink(p);
    }
    int rc = bind(fd, (struct sockaddr *)&sa, sizeof(sa));
    if (rc == 0) {
        int lr = listen(fd, 4);
        printf("  bind %s OK (listen=%d)\n", p, lr);
    } else {
        printf("  bind %s FAIL errno=%d (%s)\n", p, errno, strerror(errno));
    }
    close(fd);
}

int main(int argc, char **argv) {
    const char *dirs[] = {
        "/data/local/tmp",
        "/sdcard",
        "/storage/emulated/0",
        "/data/local",
        NULL
    };
    char path[256];
    for (int i = 0; dirs[i]; i++) {
        printf("[%s]\n", dirs[i]);
        snprintf(path, sizeof(path), "%s/.dsh_bp_%d.sock", dirs[i], i);
        try_path(path, 0);
        snprintf(path, sizeof(path), "@dsh_bp_abstract_%d", i);
        try_path(path, 1);
    }
    printf("BP2_DONE\n");
    return 0;
}
