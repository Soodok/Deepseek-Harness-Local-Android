/* execstub.c —— 最小直通桩：不做任何事，只 execv(argv[1], argv+1)
 * 用途：让 bionic 二进制走 cleaner 路径（loader 会把静态桩交给 cleaner 之外的处理，
 *       而桩 execv 到 bionic 目标时才跨边界）。
 * ★不创建任何 socket、不改任何系统状态。
 */
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s <binary> [args...]\n", argv[0]); return 2; }
    execv(argv[1], argv + 1);
    perror("execv");
    return 1;
}