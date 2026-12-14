#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <errno.h>
#include <stddef.h>
#include <stdlib.h>

static int try_bind(const char *p, int abstract, const char *label) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) { printf("  [%s] socket() errno=%d\n", label, errno); return 0; }
    struct sockaddr_un sa;
    memset(&sa, 0, sizeof(sa));
    sa.sun_family = AF_UNIX;
    if (abstract) strcpy(sa.sun_path, p);
    else { strncpy(sa.sun_path, p, sizeof(sa.sun_path) - 1); unlink(p); }
    int rc = bind(fd, (struct sockaddr *)&sa, sizeof(sa));
    int ok = 0;
    if (rc == 0) {
        int lr = listen(fd, 4);
        printf("  [%s] bind %s OK listen=%d\n", label, p, lr);
        ok = 1;
    } else {
        printf("  [%s] bind %s FAIL errno=%d (%s)\n", label, p, errno, strerror(errno));
    }
    close(fd);
    return ok;
}

int main(int argc, char **argv) {
    char priv[512];
    /* 数据目录：优先 argv[1]，否则用 cwd */
    const char *base = (argc > 1) ? argv[1] : ".";
    printf("=== base=%s\n", base);

    /* 1) App 私有目录下的具名 socket（这是真实 app_data_file） */
    snprintf(priv, sizeof(priv), "%s/dsh_priv.sock", base);
    try_bind(priv, 0, "app-private");

    /* 2) 私有目录下的抽象（无实际意义，对照） */
    try_bind("@dsh_priv_abstract", 1, "abstract");

    /* 3) public 具名（/data/local/tmp），预期失败 */
    try_bind("/data/local/tmp/.dsh_pub.sock", 0, "shell_data");

    /* 4) 抽象，预期成功 */
    try_bind("@dsh_public_abstract", 1, "abstract-shell");

    printf("BP3_DONE\n");
    return 0;
}
