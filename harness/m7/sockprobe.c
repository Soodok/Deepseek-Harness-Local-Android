#include <sys/socket.h>
#include <sys/un.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <poll.h>

int main(int argc, char **argv) {
    const char *nm = argc > 1 ? argv[1] : "dshprobe";
    char env[96]; snprintf(env, sizeof env, "ANDROID_SOCKET_%s", nm);
    const char *v = getenv(env);
    if (!v) { printf("SOCKPROBE_NOENV %s\n", env); return 2; }
    int fd = atoi(v);
    printf("SOCKPROBE_ENV %s=%d\n", env, fd);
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