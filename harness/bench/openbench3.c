/* R60：热路径基准。模拟真实场景——少数文件被反复打开（gcc 读头文件、shell 查 PATH）。
 * 20 个热文件 × 500 次 = 10000 次 open。
 */
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>

static double now_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

#define HOT 20
#define ROUNDS 500

int main(int argc, char **argv) {
    const char *dir = argc > 1 ? argv[1] : "/tmp";
    char paths[HOT][64];
    for (int i = 0; i < HOT; i++) snprintf(paths[i], sizeof paths[i], "%s/h%d", dir, i);
    { int fd = open(paths[0], O_RDONLY); if (fd < 0) { perror(paths[0]); return 1; } close(fd); }

    double t0 = now_ms();
    int ok = 0;
    for (int r = 0; r < ROUNDS; r++)
        for (int i = 0; i < HOT; i++) { int fd = open(paths[i], O_RDONLY); if (fd >= 0) { close(fd); ok++; } }
    double t1 = now_ms();

    printf("HOT files=%d opens=%d ok=%d per=%.2fus total_ms=%.1f\n",
           HOT, HOT * ROUNDS, ok, (t1 - t0) * 1000 / (HOT * ROUNDS), t1 - t0);
    return 0;
}
