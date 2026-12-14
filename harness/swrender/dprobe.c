/* density probe —— 从系统属性读真实屏幕参数并据此渲染（R202） */
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Android bionic 导出，非 root 只读系统属性也可用 */
extern int __system_property_get(const char *name, char *value);
extern int __system_property_find(const char *name);
extern const void *__system_property_read_callback;

int main(void) {
    char buf[128];
    const char *keys[] = {
        "ro.sf.lcd_density",
        "ro.hardware.egl",
        "ro.build.version.sdk",
        "ro.product.model",
        "qemu.sf.lcd_density",
        "persist.sys.sf.native_mode"
    };
    int found = 0;
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        memset(buf, 0, sizeof(buf));
        int r = __system_property_get(keys[i], buf);
        if (r > 0) { printf("PROP %s=%s\n", keys[i], buf); found++; }
        else printf("PROP %s=<none>\n", keys[i]);
    }
    printf("props_readable=%d\n", found);
    printf("DPROBE_DONE\n");
    return 0;
}
