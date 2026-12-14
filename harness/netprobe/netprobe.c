#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <netinet/in.h>
#include <arpa/inet.h>

static int unix_roundtrip(void) {
    const char *path = "/tmp/netprobe.sock";
    unlink(path);
    int srv = socket(AF_UNIX, SOCK_STREAM, 0);
    if (srv < 0) { printf("unix socket(): errno=%d\n", errno); return -1; }
    struct sockaddr_un sa; memset(&sa, 0, sizeof sa);
    sa.sun_family = AF_UNIX;
    strncpy(sa.sun_path, path, sizeof sa.sun_path - 1);
    if (bind(srv, (struct sockaddr *)&sa, sizeof sa) < 0) { printf("unix bind(): errno=%d\n", errno); close(srv); return -1; }
    if (listen(srv, 4) < 0) { printf("unix listen(): errno=%d\n", errno); close(srv); return -1; }
    int cli = socket(AF_UNIX, SOCK_STREAM, 0);
    if (connect(cli, (struct sockaddr *)&sa, sizeof sa) < 0) { printf("unix connect(): errno=%d\n", errno); close(cli); close(srv); return -1; }
    int acc = accept(srv, NULL, NULL);
    if (acc < 0) { printf("unix accept(): errno=%d\n", errno); close(cli); close(srv); return -1; }
    const char *msg = "ping";
    if (write(cli, msg, 4) != 4) { printf("unix write failed errno=%d\n", errno); }
    char buf[16] = {0};
    ssize_t n = read(acc, buf, sizeof buf - 1);
    printf("unix_roundtrip n=%zd data=%s\n", n, buf);
    close(acc); close(cli); close(srv); unlink(path);
    return (n == 4 && memcmp(buf, "ping", 4) == 0) ? 0 : -1;
}

static int tcp_roundtrip(void) {
    int srv = socket(AF_INET, SOCK_STREAM, 0);
    if (srv < 0) { printf("tcp socket(): errno=%d\n", errno); return -1; }
    int one = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in sa; memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET;
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    sa.sin_port = 0;
    if (bind(srv, (struct sockaddr *)&sa, sizeof sa) < 0) { printf("tcp bind(): errno=%d\n", errno); close(srv); return -1; }
    if (listen(srv, 4) < 0) { printf("tcp listen(): errno=%d\n", errno); close(srv); return -1; }
    socklen_t sl = sizeof sa;
    getsockname(srv, (struct sockaddr *)&sa, &sl);
    printf("tcp_port=%d\n", ntohs(sa.sin_port));
    int cli = socket(AF_INET, SOCK_STREAM, 0);
    if (connect(cli, (struct sockaddr *)&sa, sizeof sa) < 0) { printf("tcp connect(): errno=%d\n", errno); close(cli); close(srv); return -1; }
    int acc = accept(srv, NULL, NULL);
    if (acc < 0) { printf("tcp accept(): errno=%d\n", errno); close(cli); close(srv); return -1; }
    if (write(cli, "pong", 4) != 4) printf("tcp write failed errno=%d\n", errno);
    char buf[16] = {0};
    ssize_t n = read(acc, buf, sizeof buf - 1);
    printf("tcp_roundtrip n=%zd data=%s\n", n, buf);
    close(acc); close(cli); close(srv);
    return (n == 4 && memcmp(buf, "pong", 4) == 0) ? 0 : -1;
}

int main(void) {
    int a = unix_roundtrip();
    int b = tcp_roundtrip();
    printf("RESULT unix=%s tcp=%s\n", a == 0 ? "OK" : "FAIL", b == 0 ? "OK" : "FAIL");
    return (a == 0 && b == 0) ? 0 : 1;
}
