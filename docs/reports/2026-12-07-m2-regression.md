# M2 回归（R57）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 门禁扩展

`scripts/probes/m2_demo.sh` 从 4 条断言扩到 5 条，新增 `bionic_exec`：
容器内执行 `/system/bin/toybox echo BIONIC_OK`（覆盖 R54 的 bionic 通道）。

## 连跑 3 次

```
PASS proc_version
PASS system_erofs
PASS dev_zero
PASS devsocket
PASS bionic_exec
M2_DEMO PASS=5 FAIL=0

（重复 3 次，结果一致）
```

## 覆盖到的轮次

| 断言 | 覆盖 |
|---|---|
| proc_version | R34 /proc 透传 |
| system_erofs | R38（现在靠 `-m /system` 显式挂载）|
| dev_zero | R35 /dev 设备 |
| devsocket | R37 /dev/socket |
| bionic_exec | R54 bionic 二进制通道 |

**3 次全绿**，M2 这批补齐项回归通过。
