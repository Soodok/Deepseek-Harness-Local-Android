# 真机上线总门禁：D 组依赖 x86 架构，改为三态 SKIP

日期：2026-12-10　设备：真机 PLZ110 / arm64-v8a（非 root）+ 模拟器 x86_64

## 现象

真机跑 `deliverable_gate.sh`（改前）：

```
A=PASS  B=PASS  C=PASS  D=FAIL
DELIVERABLE_GATE=FAIL
```

单独跑 D 组：

```
PRECHECK_MISSING /data/user/0/app.dsh.runtime/files/libld5.so
PRECHECK_MISSING …/rootfs/alpine/tmp/initsock4
PRECHECK_MISSING …/rootfs/alpine/tmp/sp2
DELIVERABLE_FDPASS=PRECHECK_FAIL
```

## 定性：不是能力退化，是架构不匹配

`r8_fdpass_gate.sh` 头部写得很清楚：

```
# 依赖：files/libld.so（loader）、files/rootfs/alpine/tmp/{initsock4,sp2}
#       initsock4 = 静态桩、sp2 = 动态 bionic 探针
OUT=$(timeout 20 "$LOADER" -m /system:/system "$R/rootfs/alpine" /lib/ld-musl-x86_64.so.1 /tmp/initsock4 /tmp/sp2)
```

它写死 `ld-musl-x86_64.so.1`、依赖 x86 的 alpine rootfs 与两个 x86 探针 —— **arm64 上根本跑不了**。

（另外：直接从 shell 跑这道门禁时，`[ -e /data/user/0/<pkg>/… ]` 因权限看不到文件，也会报 MISSING；
它的正确用法是 `run-as $PKG sh -c 'sh …'`。这一条本轮未改，只是记下。）

## 改法：按架构三态

```sh
DABI=$(getprop ro.product.cpu.abi 2>/dev/null)
D_SKIP=0
case "$DABI" in
  x86_64) DR8=$(run-as $PKG sh -c 'sh /data/local/tmp/r8gate.sh' …) ;;
  *) echo "SKIP D: r8 门禁依赖 x86_64 rootfs（当前 abi=$DABI）"; D_SKIP=1 ;;
esac
…
if [ "$D_SKIP" = "1" ]; then echo 'D=SKIP (arch)'; else <原逻辑>; fi
```

要点：**x86_64 上 D 失败仍然记 FAIL（不降级）**，只有架构不支持才 SKIP。

## 双设备实测

| 设备 | A | B | C | D | 总判定 |
|---|---|---|---|---|---|
| 真机 arm64 | PASS | PASS | PASS | **SKIP (arch)** | PASS |
| 模拟器 x86_64 | PASS | PASS | PASS | PASS（16/16） | PASS |

真机 C 组：`restarts=3 max_gap_ms=2450`。

## 待办（未做）

如果想让 arm64 也验 fd 传递，需要在真机上补 aarch64 的 rootfs 与 `initsock4`/`sp2` 的 arm64 版本，
并把门禁里的 musl 路径参数化（现在写死 x86_64）。这是一项独立工作，本轮只做了「不许它假红」。
