/* R8 桩 v2：为 tombstoned 造 init 风格的三个 ANDROID_SOCKET_* 环境，再 exec 真正的二进制。
 * 三个 socket 名字来自 tombstoned 二进制的 strings：
 *   ANDROID_SOCKET_tombstoned / _crash / _intercept（R87 实测缺任意一个都 getenv NULL → signal 6）
 * ★本桩必须静态编译：它自己不经过 cleaner，真正的 cleaner 边界在它 exec tombstoned 时发生。
 */
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int mk(const char *name, const char *path) {
    int fd = socket(AF_UNIX, SOCK_SEQPACKET, 0);   /* ★seqpacket：stream 会让 crash_dump 报 Protocol wrong type */
    if (fd < 0) { perror("socket"); return -1; }
    // ★绝不 unlink 已存在的 socket！第一次试的时候我把真系统的
    //   /dev/socket/tombstoned* 删掉了，等于破坏了正在运行的系统服务。
    //   正确做法：目标已存在就直接报错退出，让调用方自己决定要不要动。
    if (access(path, F_OK) == 0) {
        fprintf(stderr, "STUB_REFUSE %s already exists\n", path);
        return -1;
    }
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
    // ★socket 必须建在 /dev/socket 下！实测（pathprobe.c，2026-12-09）：
//   libcutils 的 android_get_control_socket 会校验 fd 对应的 socket 路径，
//   只有 /dev/socket/<name> 通过；建在 /tmp 时返回 -1 且 errno=0（表现为 "Success"）。
//   这也是 tombstoned 报 "failed to get socket from init: Success" 的真因。
// ★两条硬约束（2026-12-09 实测，pathprobe.c 对照）：
//   1) socket 必须建在 /dev/socket 下（建在 /tmp 时 android_get_control_socket 失败）
//   2) 路径必须**严格等于** /dev/socket/<name>，**不能带 .sock 后缀**
//      （libcutils 逐字符比对路径与 ANDROID_SOCKET_ 后的名字）
//   不满足时返回 -1 且 errno=0，症状就是 "failed to get socket from init: Success"。
const char *base = getenv("STUB_BASE") ? getenv("STUB_BASE") : "/dev/socket";
    char p1[128], p2[128], p3[128], p4[128];
    snprintf(p1, sizeof p1, "%s/tombstoned", base);
    snprintf(p2, sizeof p2, "%s/tombstoned_crash", base);
    snprintf(p3, sizeof p3, "%s/tombstoned_intercept", base);
    if (mk("ANDROID_SOCKET_tombstoned", p1) < 0) return 1;
    if (mk("ANDROID_SOCKET_tombstoned_crash", p2) < 0) return 1;
    if (mk("ANDROID_SOCKET_tombstoned_intercept", p3) < 0) return 1;
    // ★第 4 个 socket：tombstoned_java_trace（R87 只测了 3 个，实际需要 4 个）
    snprintf(p4, sizeof p4, "%s/tombstoned_java_trace", base);
    if (mk("ANDROID_SOCKET_tombstoned_java_trace", p4) < 0) return 1;
    fflush(stdout);
    if (argc < 2) { fprintf(stderr, "usage: %s <binary> [args...]\n", argv[0]); return 2; }
    execv(argv[1], argv + 1);
    perror("execv");
    return 1;
}