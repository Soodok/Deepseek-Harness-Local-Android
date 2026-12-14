// evscan: 列出 /dev/input/* 的名字与本设备节点，用于对比 EventHub 视角
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <sys/ioctl.h>
#include <linux/input.h>
int main(void) {
  DIR* d = opendir("/dev/input");
  if (!d) { perror("opendir"); return 1; }
  struct dirent* e;
  int n = 0;
  while ((e = readdir(d))) {
    if (strncmp(e->d_name, "event", 5) != 0) continue;
    char p[128]; snprintf(p, sizeof(p), "/dev/input/%s", e->d_name);
    int fd = open(p, O_RDONLY | O_NONBLOCK);
    char name[256] = {0};
    char phys[256] = {0};
    if (fd >= 0) {
      ioctl(fd, EVIOCGNAME(sizeof(name)-1), name);
      ioctl(fd, EVIOCGPHYS(sizeof(phys)-1), phys);
      close(fd);
    }
    printf("NODE %s name=%s phys=%s\n", e->d_name, name, phys);
    n++;
  }
  closedir(d);
  printf("TOTAL %d\n", n);
  return 0;
}
