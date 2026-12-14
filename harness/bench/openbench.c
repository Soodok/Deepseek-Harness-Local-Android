/* R60：路径翻译开销量化。
 * 用法： openbench <dir>
 *   <dir>/same.txt   —— 重复 open 同一路径
 *   <dir>/f0..f4999  —— 每次 open 不同路径
 */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <string.h>

static double now_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

#define N 5000

int main(int argc, char **argv) {
    const char *dir = argc > 1 ? argv[1] : "/tmp";
    char same[512], path[512];
    snprintf(same, sizeof same, "%s/same.txt", dir);
    { int fd = open(same, O_RDONLY); if (fd < 0) { perror(same); return 1; } close(fd); }

    for (int i = 0; i < 200; i++) { int fd = open(same, O_RDONLY); if (fd >= 0) close(fd); }

    double t0 = now_ms();
    int ok1 = 0;
    for (int i = 0; i < N; i++) { int fd = open(same, O_RDONLY); if (fd >= 0) { close(fd); ok1++; } }
    double t1 = now_ms();

    double t2 = now_ms();
    int ok2 = 0;
    for (int i = 0; i < N; i++) {
        snprintf(path, sizeof path, "%s/f%d", dir, i);
        int fd = open(path, O_RDONLY);
        if (fd >= 0) { close(fd); ok2++; }
    }
    double t3 = now_ms();

    printf("SAME N=%d ok=%d ms=%.1f per=%.2fus\n", N, ok1, t1 - t0, (t1 - t0) * 1000 / N);
    printf("DIFF N=%d ok=%d ms=%.1f per=%.2fus\n", N, ok2, t3 - t2, (t3 - t2) * 1000 / N);
    return 0;
}
