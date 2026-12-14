// uinject: 通过 /dev/uinput 合成触摸/按键事件，并从 /dev/input/eventN 读回验证
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <dirent.h>
#include <sys/ioctl.h>
#include <linux/input.h>
#include <linux/uinput.h>

static int find_event_by_name(const char* want, char* out, size_t outsz) {
  DIR* d = opendir("/dev/input");
  if (!d) return -1;
  struct dirent* e;
  while ((e = readdir(d))) {
    if (strncmp(e->d_name, "event", 5) != 0) continue;
    char path[128];
    snprintf(path, sizeof(path), "/dev/input/%s", e->d_name);
    int fd = open(path, O_RDONLY | O_NONBLOCK);
    if (fd < 0) continue;
    char name[256] = {0};
    if (ioctl(fd, EVIOCGNAME(sizeof(name)-1), name) >= 0 && strcmp(name, want) == 0) {
      snprintf(out, outsz, "%s", path);
      close(fd);
      closedir(d);
      return 0;
    }
    close(fd);
  }
  closedir(d);
  return -1;
}

int main(int argc, char** argv) {
  int hold = 0;
  if (argc > 1 && strcmp(argv[1], "--hold") == 0) hold = argc > 2 ? atoi(argv[2]) : 15;
  int ufd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
  if (ufd < 0) { printf("OPEN_UINPUT_FAIL errno=%d(%s)\n", errno, strerror(errno)); return 1; }
  printf("OPEN_UINPUT ok fd=%d\n", ufd);

  ioctl(ufd, UI_SET_EVBIT, EV_SYN);
  ioctl(ufd, UI_SET_EVBIT, EV_KEY);
  ioctl(ufd, UI_SET_EVBIT, EV_ABS);
  ioctl(ufd, UI_SET_KEYBIT, BTN_TOUCH);
  ioctl(ufd, UI_SET_PROPBIT, INPUT_PROP_DIRECT);
  ioctl(ufd, UI_SET_ABSBIT, ABS_X);
  ioctl(ufd, UI_SET_ABSBIT, ABS_Y);

  struct uinput_abs_setup absx;
  memset(&absx, 0, sizeof(absx));
  absx.code = ABS_X;
  absx.absinfo.minimum = 0; absx.absinfo.maximum = 1000;
  ioctl(ufd, UI_ABS_SETUP, &absx);
  absx.code = ABS_Y;
  ioctl(ufd, UI_ABS_SETUP, &absx);

  struct uinput_setup us;
  memset(&us, 0, sizeof(us));
  snprintf(us.name, sizeof(us.name), "dsh-uinject");
  us.id.bustype = BUS_VIRTUAL; us.id.vendor = 0x1234; us.id.product = 0x5678; us.id.version = 1;
  if (ioctl(ufd, UI_DEV_SETUP, &us) < 0) { printf("DEV_SETUP_FAIL errno=%d\n", errno); close(ufd); return 1; }
  if (ioctl(ufd, UI_DEV_CREATE) < 0) { printf("DEV_CREATE_FAIL errno=%d(%s)\n", errno, strerror(errno)); close(ufd); return 1; }
  printf("DEV_CREATED name=dsh-uinject\n");
  usleep(400000);

  char evpath[128] = {0};
  if (find_event_by_name("dsh-uinject", evpath, sizeof(evpath)) != 0) {
    printf("FIND_EVENT_FAIL (device not registered as input node)\n");
    ioctl(ufd, UI_DEV_DESTROY); close(ufd); return 2;
  }
  printf("FIND_EVENT ok %s\n", evpath);

  int rfd = open(evpath, O_RDONLY | O_NONBLOCK);
  if (rfd < 0) { printf("OPEN_EVENT_FAIL errno=%d\n", errno); ioctl(ufd, UI_DEV_DESTROY); close(ufd); return 3; }

  struct input_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.type = EV_ABS; ev.code = ABS_X; ev.value = 500; write(ufd, &ev, sizeof(ev));
  memset(&ev, 0, sizeof(ev));
  ev.type = EV_ABS; ev.code = ABS_Y; ev.value = 300; write(ufd, &ev, sizeof(ev));
  memset(&ev, 0, sizeof(ev));
  ev.type = EV_KEY; ev.code = BTN_TOUCH; ev.value = 1; write(ufd, &ev, sizeof(ev));
  memset(&ev, 0, sizeof(ev));
  ev.type = EV_SYN; ev.code = SYN_REPORT; ev.value = 0; write(ufd, &ev, sizeof(ev));
  usleep(200000);

  int n = 0, keys = 0, gotx = 0, goty = 0;
  while (read(rfd, &ev, sizeof(ev)) == sizeof(ev)) {
    n++;
    if (ev.type == EV_KEY && ev.code == BTN_TOUCH && ev.value == 1) keys++;
    if (ev.type == EV_ABS && ev.code == ABS_X) gotx = ev.value;
    if (ev.type == EV_ABS && ev.code == ABS_Y) goty = ev.value;
    if (n >= 32) break;
  }
  printf("READBACK events=%d btn_touch_down=%d abs_x=%d abs_y=%d\n", n, keys, gotx, goty);

  close(rfd);
  if (hold > 0) { printf("HOLD_START name=dsh-uinject secs=%d\n", hold); fflush(stdout); sleep(hold); printf("HOLD_END\n"); }
  ioctl(ufd, UI_DEV_DESTROY);
  close(ufd);
  printf("SYNTH_DONE\n");
  return (n > 0 && keys > 0) ? 0 : 4;
}
