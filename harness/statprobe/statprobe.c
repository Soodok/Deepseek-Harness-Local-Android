#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <sys/stat.h>

int main(void) {
    struct stat st;
    int r;
    errno = 0; r = stat("/bin/cat", &st);
    printf("stat       rc=%d errno=%d (%s)\n", r, errno, strerror(errno));
    errno = 0; r = lstat("/bin/cat", &st);
    printf("lstat      rc=%d errno=%d (%s)\n", r, errno, strerror(errno));
    errno = 0; int fd = open("/bin/cat", O_RDONLY);
    printf("open       fd=%d errno=%d (%s)\n", fd, errno, strerror(errno));
    if (fd >= 0) close(fd);
    errno = 0; r = access("/bin/cat", X_OK);
    printf("access     rc=%d errno=%d (%s)\n", r, errno, strerror(errno));
    errno = 0; r = faccessat(AT_FDCWD, "/bin/cat", X_OK, 0);
    printf("faccessat  rc=%d errno=%d (%s)\n", r, errno, strerror(errno));
    char buf[256];
    errno = 0; r = (int)readlink("/bin/cat", buf, sizeof buf);
    printf("readlink   rc=%d errno=%d (%s)\n", r, errno, strerror(errno));
    return 0;
}
