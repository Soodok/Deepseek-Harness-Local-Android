# R251：回滚与恢复演练

日期：2026-12-07　设备：emulator-5570　判据：**设备可在 1 分钟内回到原状态**

## 演练脚本

`scripts/probes/rb_drill.sh` —— 备份 → 拆除 → 校验 → 还原 → 复验，全流程自带计时。

```bash
adb push scripts/probes/rb_drill.sh /data/local/tmp/
adb shell 'sh /data/local/tmp/rb_drill.sh'
```

## 步骤与实测输出

```
BK_RC=0 BK_SIZE=456704
GONE_SOCK=1 GONE_DEX=1 NO_PROC=1
SVC_BASE=264 SVC_NOW=264 STO_BASE=running STO_NOW=running
RESTORE_RC=0 DEX_BACK=1 ELAPSED=1s
```

| 检查 | 含义 | 实测 |
|---|---|---|
| BK_RC / BK_SIZE | 备份成功 | 0 / 456704 字节 |
| GONE_SOCK | broker socket 已消失 | 1 |
| GONE_DEX | harness dex 已删除 | 1 |
| NO_PROC | 没有残留的 AmsHook 进程 | 1 |
| SVC_BASE vs SVC_NOW | 宿主 binder 服务数不变 | 264 = 264 |
| STO_BASE vs STO_NOW | storaged 仍 running | running = running |
| RESTORE_RC / DEX_BACK | 还原成功 | 0 / 1 |
| ELAPSED | 全流程耗时 | **1 s**（判据 ≤60 s）|

连续 3 次：`RB_DRILL PASS` ×3。

## 回滚后再验

```
M7_MATRIX PASS=10 FAIL=0 TOTAL=10
```

即「拆掉再装回去」之后骨架仍然可用，不是只删干净了事。

## 两个坑

1. **socket 不能进 tar**：`usbinder.sock` 是 socket 文件，tar 打包返回 rc=1（虽仍能生成包）。它属于瞬态对象，随 broker 重启重建，所以备份集只含 `amshook.dex` 与 `usbinder/` 目录。
2. **`set -u` 下变量名写错会静默中断**：判定行里误写成 `$SVC_BASE`（真名是 `BASE_SVC`），脚本在 if 处直接报 `parameter not set`，PASS/FAIL 都不打印——看起来像「没输出」。这也是必须先看完整输出、不能只看末行的原因。
