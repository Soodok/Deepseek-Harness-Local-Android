#include <sys/socket.h>
#include <sys/un.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <poll.h>
#include <dirent.h>

int main(int argc, char **argv) {
    const char *nm = argc > 1 ? argv[1] : "dshprobe";
    char env[96]; snprintf(env, sizeof env, "ANDROID_SOCKET_%s", nm);
    const char *v = getenv(env);
    if (!v) { printf("SOCKPROBE_NOENV %s\n", env); return 2; }
    int fd = atoi(v);
    printf("SOCKPROBE_ENV %s=%d\n", env, fd);

    // ★诊断：把实际环境里的 ANDROID_SOCKET_* 全打出来，并逐个验 fd
    fprintf(stderr, "SOCKPROBE_FDS_BEGIN\n");
    {
        extern char **environ;
        for (char **e = environ; *e; e++) {
            if (strncmp(*e, "ANDROID_SOCKET_", 15) == 0) {
                const char *eq = strchr(*e, '=');
                int n = eq ? atoi(eq + 1) : -1;
                fprintf(stderr, "SOCKPROBE_ENVLINE %s fdc=%d\n", *e, (n >= 0) ? fcntl(n, F_GETFD) : -2);
            }
        }
    }
    // 逐个列 /proc/self/fd
    {
        fprintf(stderr, "SOCKPROBE_PROCFDS ");
        DIR *d = opendir("/proc/self/fd");
        if (d) { struct dirent *de; while ((de = readdir(d))) fprintf(stderr, "%s ", de->d_name); closedir(d); }
        fprintf(stderr, "\n");
    }
    int ok = fcntl(fd, F_GETFD);
    printf("SOCKPROBE_FDVALID rc=%d\n", ok);
    if (ok < 0) { printf("SOCKPROBE_RESULT fd_invalid\n"); return 3; }
    int acc = 0; unsigned int al = sizeof acc;
    if (getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &acc, &al) < 0) acc = -1;
    printf("SOCKPROBE_LISTEN acceptconn=%d\n", acc);
    int fsz = 0; unsigned int fl = sizeof fsz;
    if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &fsz, &fl) < 0) fsz = -1;
    printf("SOCKPROBE_TYPE type=%d\n", fsz);
    char lp[128] = {0}; unsigned int ll = sizeof lp;
    int lo = getsockname(fd, (struct sockaddr *)&lp, &ll);
    printf("SOCKPROBE_GETSOCKNAME rc=%d path=%s\n", lo, lp);
    printf("SOCKPROBE_RESULT ok\n");
    return 0;
}