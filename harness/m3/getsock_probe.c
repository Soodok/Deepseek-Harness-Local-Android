/* R87 探针：模拟 android_get_control_socket 的全部检查步骤，
 * 打印它到底在第几步失败。用 bionic 编译（与 tombstoned 同 ABI）。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <errno.h>

int main(int argc, char **argv) {
    const char *name = argc > 1 ? argv[1] : "tombstoned";
    char key[128];
    snprintf(key, sizeof key, "ANDROID_SOCKET_%s", name);
    const char *v = getenv(key);
    printf("STEP1 getenv %s = %s\n", key, v ? v : "(null)");
    if (!v) { printf("RESULT NULL_ENV\n"); return 0; }
    int fd = atoi(v);
    printf("STEP2 fd = %d\n", fd);
    struct stat sb;
    if (fstat(fd, &sb) < 0) { printf("STEP3 fstat FAIL errno=%d %s\n", errno, strerror(errno)); printf("RESULT FSTAT_FAIL\n"); return 0; }
    printf("STEP3 fstat OK mode=%o issock=%d\n", (unsigned)sb.st_mode, S_ISSOCK(sb.st_mode) ? 1 : 0);
    int type = 0; socklen_t sl = sizeof type;
    if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &sl) < 0) { printf("STEP4 getsockopt FAIL errno=%d %s\n", errno, strerror(errno)); printf("RESULT GETSOCKOPT_FAIL\n"); return 0; }
    printf("STEP4 getsockopt OK type=%d\n", type);
    struct sockaddr_un sa; socklen_t sal = sizeof sa;
    memset(&sa, 0, sizeof sa);
    if (getsockname(fd, (struct sockaddr *)&sa, &sal) < 0) { printf("STEP5 getsockname FAIL errno=%d\n", errno); }
    else printf("STEP5 getsockname path=%s family=%d\n", sa.sun_path, (int)sa.sun_family);
    printf("RESULT ALL_OK\n");
    return 0;
}
