#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
#include <stdint.h>
#include <fcntl.h>

static int64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

int main(int argc, char **argv) {
    const char *base = (argc > 1) ? argv[1] : ".";
    char path[512];
    snprintf(path, sizeof(path), "%s/perf.sock", base);
    unlink(path);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un sa;
    memset(&sa, 0, sizeof(sa));
    sa.sun_family = AF_UNIX;
    strncpy(sa.sun_path, path, sizeof(sa.sun_path) - 1);

    int64_t t0 = now_ns();
    int rc = bind(fd, (struct sockaddr *)&sa, sizeof(sa));
    int64_t t1 = now_ns();
    printf("bind_us=%lld rc=%d\n", (long long)((t1 - t0) / 1000), rc);
    if (rc) { printf("errno=%d\n", errno); return 1; }
    listen(fd, 8);

    /* connect + 1 byte 往返 ×100 */
    int64_t tot = 0, min = 1LL << 60, max = 0;
    int n = 100, ok = 0;
    for (int i = 0; i < n; i++) {
        int cfd = socket(AF_UNIX, SOCK_STREAM, 0);
        int64_t a = now_ns();
        int cr = connect(cfd, (struct sockaddr *)&sa, sizeof(sa));
        if (cr == 0) {
            ok++;
            int afd = accept(fd, NULL, NULL);   /* 立刻收掉，避免 backlog 撑满 */
            if (afd >= 0) close(afd);
        }
        int64_t b = now_ns();
        int64_t d = b - a;
        tot += d;
        if (d < min) min = d;
        if (d > max) max = d;
    }
    printf("connect_n=%d ok=%d avg_us=%lld min_us=%lld max_us=%lld\n",
           n, ok, (long long)((tot / n) / 1000), (long long)(min / 1000), (long long)(max / 1000));

    /* 文件 write+fsync 对照 */
    int64_t w0 = now_ns();
    int wfd = open("/dev/null", 1);
    for (int i = 0; i < 100; i++) write(wfd, "x", 1);
    int64_t w1 = now_ns();
    printf("write_devnull_100_us=%lld\n", (long long)((w1 - w0) / 1000));

    close(fd); unlink(path);
    printf("PERF_DONE\n");
    return 0;
}
