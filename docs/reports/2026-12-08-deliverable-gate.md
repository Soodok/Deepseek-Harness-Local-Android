# 交付总门禁：三条独立能力，一条命令一次判定

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　**非 root**　域：`u:r:runas_app:s0`
　App：真实 `app.dsh.runtime`

## 一、结论

```
===== A: binder (r171) =====
R171 PASS=10 FAIL=0 TOTAL=10
===== B: rendering (r203) =====
R203 PASS=9 FAIL=0 TOTAL=9
===== C: restart (r165) =====
restarts=4 max_gap_ms=2237
C=PASS
===== SUMMARY =====
A=PASS
B=PASS
C=PASS
DELIVERABLE_GATE=PASS
```

连续三次：

```
DELIVERABLE_GATE=PASS
DELIVERABLE_GATE=PASS
DELIVERABLE_GATE=PASS
```

## 二、为什么需要这一条

到本轮为止，这个项目有三块互不相干的能力各自有门禁：

| 能力 | 门禁 | 断言数 |
|---|---|---|
| A. binder 服务栈 | `r171_m5_matrix.sh` | 10 |
| B. 渲染（GPU/CPU/回传）| `r203_m6_matrix.sh` | 9 |
| C. init 崩溃重启 | 内联在 R165 实验里 | 1 个数值 |

**但没有一条命令能回答「这个交付整体还成立吗」。**

三块能力各自绿、合起来却退化的情形是存在的：

| 情形 | 单块门禁 | 整体 |
|---|---|---|
| binder 把 App 私有目录写满，渲染拿不到内存 | A 绿、B 绿（各自先跑）| **实际会挂** |
| 连续跑三次后残留进程占 GPU | 单次都绿 | 第三次挂 |
| miniinit 的重启把 broker socket 删了 | C 绿 | A 下一轮挂 |

所以必须有**一个按顺序跑完三块、并给出统一判定**的门禁。

## 三、门禁结构

```sh
A=$(sh /data/local/tmp/r171.sh  | grep '^R171 PASS')
B=$(sh /data/local/tmp/r203.sh  | grep '^R203 PASS')
# C：跑 miniinit，从时间戳算相邻最大间隔
for S in $(cat files/stamps.txt); do
  [ $PREV -ne 0 ] && D=$((S-PREV)) && [ $D -gt $MAX ] && MAX=$D
done
C=FAIL; [ $MAX -gt 0 ] && [ $MAX -lt 5000 ] && C=PASS

OC=0
case "$A" in *'FAIL=0'*) echo 'A=PASS';; *) echo 'A=FAIL'; OC=1;; esac
case "$B" in *'FAIL=0'*) echo 'B=PASS';; *) echo 'B=FAIL'; OC=1;; esac
[ "$C" = PASS ] || OC=1
if [ $OC -eq 0 ]; then echo 'DELIVERABLE_GATE=PASS'; else echo 'DELIVERABLE_GATE=FAIL'; fi
exit $OC
```

**关键：`exit $OC` 让门禁有真实退出码**，可以直接被 CI 或脚本链接管。

## 四、C 项的口径

`max_gap_ms` 是「相邻两次崩溃之间的最大间隔」= 从崩溃到下次起来的最长时间。

| 轮次 | restarts | max_gap_ms |
|---|---|---|
| 首次 | 4 | **2237** |
| 三连第 1 次 | — | 通过 |
| 三连第 2 次 | — | 通过 |
| 三连第 3 次 | — | 通过 |

门槛 5000ms，实测 1541–2662ms（R165 三轮 + 本轮 2237ms）。

## 五、与 R248/R247 的关系

| 门禁 | 覆盖 | 域 |
|---|---|---|
| `m2_matrix.sh` | 容器 43 项 | 模拟器 root |
| `m7_matrix.sh` | 假 AMS 10 项 | 模拟器 root |
| `r171_m5_matrix.sh` | binder 10 项 | **真机非 root** |
| `r203_m6_matrix.sh` | 渲染 9 项 | **真机非 root** |
| **`deliverable_gate.sh`** | **上述 M5 + M6 + 重启，20 项** | **真机非 root** |

前两个是「探索期门禁」（模拟器 + root 才能跑），
后三个是「交付期门禁」（真机 + 非 root），**这一条是交付期总门禁**。

## 六、前置依赖

App 私有目录需有：

```
dsh_br  dsh_srv  dsh_cli  dsh_shim.so   ← binder 栈
egl  gpur  shmf  rl  swr               ← 渲染
miniinit  crash.sh  r165.rc            ← 重启
```

设备上还需 `/data/local/tmp/r171.sh` 与 `/data/local/tmp/r203.sh`。

**这条门禁自己不检查前置文件**——这是已知不足（R171 那轮踩过：文件被清理删除后第一个断言才报错）。

## 七、可复现

```sh
adb push scripts/probes/deliverable_gate.sh /data/local/tmp/gate.sh
adb push scripts/probes/r171_m5_matrix.sh     /data/local/tmp/r171.sh
adb push scripts/probes/r203_m6_matrix.sh     /data/local/tmp/r203.sh
adb shell 'sh /data/local/tmp/gate.sh'; echo "exit=$?"
```