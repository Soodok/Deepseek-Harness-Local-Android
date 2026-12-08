/* inprobe —— 直接 open /dev/input/*，让 errno 说话（R196 的前提验证） */
#include <stdio.h>
#include <fcntl.h>
#include <errno.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <linux/input.h>

static void try_open(const char *path) {
    int fd = open(path, O_RDONLY | O_NONBLOCK);
    printf("open %s -> fd=%d errno=%d (%s)\n", path, fd, fd < 0 ? errno : 0, fd < 0 ? strerror(errno) : "ok");
    if (fd >= 0) {
        /* 拿设备名，证明这是真的输入设备 */
        char name[128] = {0};
        if (ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name) == 0)
            printf("  EVIOCGNAME=%s\n", name);
        struct input_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        printf("  read() n=%zd errno=%d (%s)\n", n, n < 0 ? errno : 0, n < 0 ? strerror(errno) : "data");
        close(fd);
    }
}

int main(void) {
    printf("INPROBE_START uid=%d\n", getuid());
    try_open("/dev/input/event0");
    try_open("/dev/input/event1");
    try_open("/dev/input/event2");
    try_open("/dev/uhid");
    printf("INPROBE_DONE\n");
    return 0;
}
