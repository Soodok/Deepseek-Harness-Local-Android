/* jprobe —— 在 App 域里用 DexClassLoader 加载自研 dex（R112 的错误结论要推翻或证实）
 *
 * C 程序没法直接做这件事，所以这个探针其实是 java：用 ART 的 app_process
 * 直接跑一个内嵌的 Java 类，验证「App 域能不能加载自研 dex」。
 *
 * 但如果 App 域连 /system/bin/app_process 都 stat 不了（R196 同类拦截），
 * 那这条路一开始就断，本探针会立刻给出那条证据。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/stat.h>

static void probe(const char *p) {
    struct stat st;
    int rc = stat(p, &st);
    printf("stat %s -> rc=%d errno=%d (%s)", p, rc, rc ? errno : 0, rc ? strerror(errno) : "ok");
    if (rc == 0) printf(" size=%lld mode=%o", (long long)st.st_size, st.st_mode);
    printf("\n");
    if (rc == 0) {
        int fd = open(p, O_RDONLY);
        printf("  open -> fd=%d errno=%d (%s)\n", fd, fd < 0 ? errno : 0, fd < 0 ? strerror(errno) : "ok");
        if (fd >= 0) close(fd);
    }
}

int main(void) {
    printf("JPROBE_START uid=%d\n", getuid());
    probe("/system/bin/app_process");
    probe("/system/bin/app_process64");
    probe("/system/bin/dalvikvm");
    probe("/system/framework/framework.jar");
    probe("/apex/com.android.art/bin/app_process64");
    printf("JPROBE_DONE\n");
    return 0;
}
