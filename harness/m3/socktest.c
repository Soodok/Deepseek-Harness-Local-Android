// socktest.c —— R37 探针：验证 init 建的 socket 真的能用。
// 做三件事：读 ANDROID_SOCKET_dsh_probe、listener 自查、再试一次 bind 同名路径（应被拒）。
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>

int main(void) {
    const char *v = getenv("ANDROID_SOCKET_dsh_probe");
    if (!v || !v[0]) { printf("SOCKTEST_NO_ENV\n"); return 1; }
    printf("SOCKTEST_ENV_OK=%s\n", v);
    int fd = atoi(v);

    struct stat st;
    if (fstat(fd, &st) < 0) { printf("SOCKTEST_FSTAT_FAIL\n"); return 1; }
    if (!S_ISSOCK(st.st_mode)) { printf("SOCKTEST_NOT_SOCK\n"); return 1; }

    int type = 0; socklen_t tl = sizeof type;
    if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &tl) < 0) { printf("SOCKTEST_GETSOCKOPT_FAIL\n"); return 1; }
    printf("SOCKTEST_TYPE=%d\n", type);

    // 确认它在监听（SO_ACCEPTCONN 为 1）
    int acc = 0; socklen_t al = sizeof acc;
    if (getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &acc, &al) == 0 && acc)
        printf("SOCKTEST_LISTEN_OK\n");
    else
        printf("SOCKTEST_NOT_LISTENING\n");

    // 再 bind 同一路径应当失败（地址已被占）
    struct sockaddr_un sa;
    memset(&sa, 0, sizeof sa);
    sa.sun_family = AF_UNIX;
    snprintf(sa.sun_path, sizeof sa.sun_path, "/dev/socket/dsh_probe");
    int fd2 = socket(AF_UNIX, SOCK_SEQPACKET, 0);
    if (fd2 >= 0) {
        if (bind(fd2, (struct sockaddr *)&sa, sizeof sa) < 0) {
            printf("SOCKTEST_ALREADY_BOUND errno=%d\n", errno);
        } else {
            printf("SOCKTEST_REBIND_SUCCEEDED\n");
        }
        close(fd2);
    }
    return 0;
}
