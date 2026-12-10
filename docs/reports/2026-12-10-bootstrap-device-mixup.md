# 更正：bootstrap 默认推到真机，模拟器上的 loader 一直没换过

日期：2026-12-10

## 发现的证据链

1. 早前报告「换 loader 后 `DELIVERABLE_GATE=PASS`」。
2. 今天核对三方 md5 时发现数字对不上：

```
本地 build                     5c135682…  69920 字节  12-10 13:03
/data/local/tmp/libdsh_alpine.so 5c135682…  69920 字节  12-10 13:03   ← 手工 push 的，对的
/data/local/tmp/libld5.so        c3fba9ef…  70128 字节  12-09 05:21   ← 旧
app.dsh.runtime/files/libld5.so  b855c076…  70912 字节  12-09 06:38   ← 旧（门禁用这个）
```

3. 跑 `bash -x scripts/bootstrap_device.sh` 抓到根因：

```
+ /d/AndroidWatch_ADB_ToolBox/adb/adb.exe -s 192.168.101.21:9000 shell 'run-as app.dsh.runtime sha256sum files/libld5.so …'
```

**推的是真机**。脚本第 15 行：

```sh
SERIAL="${SERIAL:-192.168.101.21:9000}"
```

默认值是真机 serial，模拟器上不加 `SERIAL=emulator-5570` 就会静默推到另一台设备。

## 影响范围（诚实修订）

| 结论 | 修订前 | 修订后 |
|---|---|---|
| 12-10 那次 `DELIVERABLE_GATE=PASS` | 被当作「新 loader 通过」 | **实际跑在模拟器旧 loader（12-09 70912 字节）上**，不能作为新 loader 的证据 |
| 真机 | 记录为「持续离线」 | **现在在线**（`adb devices` 可见 `192.168.101.21:9000`，且被 bootstrap 写入了新 loader 与门禁脚本）|

## 重跑（显式指定设备）

```sh
SERIAL=emulator-5570 ABI=x86_64 bash scripts/bootstrap_device.sh
# → BOOTSTRAP_RESULT=PASS
# → run-as … sha256sum files/libld5.so = 518c9ac1…（69920 字节，新）

adb -s emulator-5570 shell "sh /data/local/tmp/deliverable_gate.sh"
```

```
A: R171 PASS=10 FAIL=0
B: R203 PASS=9  FAIL=0
C: restarts=7 max_gap_ms=1318   C=PASS
D: R8_GATE PASS=16 FAIL=0
DELIVERABLE_GATE=PASS
```

**这次是新 loader（518c9ac1 / 69920 字节）实跑。**

## 教训

1. **多设备环境下，脚本的默认 device 就是被测对象的一部分**。门禁报绿只能说明「某台设备上绿了」。
2. 校验三方哈希（本地构建 / 公共目录 / 私有目录）比任何「PASS」字样都可靠——这次就是靠 md5 对不上才追下去的。
3. bootstrap 自己的 sha256 校验是有效的（它校验的是真机，真机上确实一致），**它没错，是我用错了设备**。
