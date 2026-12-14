/* R60：路径解析缓存基准（两遍法）。
 * pass A：5000 个不同路径（缓存必 miss）
 * pass B：同样 5000 个路径再来一遍（缓存应命中）
 */
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>

static double now_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

#define N 5000
static char paths[N][64];

int main(int argc, char **argv) {
    const char *dir = argc > 1 ? argv[1] : "/tmp";
    for (int i = 0; i < N; i++) snprintf(paths[i], sizeof paths[i], "%s/f%d", dir, i);
    { int fd = open(paths[0], O_RDONLY); if (fd < 0) { perror(paths[0]); return 1; } close(fd); }

    double t0 = now_ms();
    int okA = 0;
    for (int i = 0; i < N; i++) { int fd = open(paths[i], O_RDONLY); if (fd >= 0) { close(fd); okA++; } }
    double t1 = now_ms();
    int okB = 0;
    for (int i = 0; i < N; i++) { int fd = open(paths[i], O_RDONLY); if (fd >= 0) { close(fd); okB++; } }
    double t2 = now_ms();

    printf("PASS_A miss-heavy  N=%d ok=%d per=%.2fus\n", N, okA, (t1 - t0) * 1000 / N);
    printf("PASS_B cache-warm  N=%d ok=%d per=%.2fus\n", N, okB, (t2 - t1) * 1000 / N);
    return 0;
}
