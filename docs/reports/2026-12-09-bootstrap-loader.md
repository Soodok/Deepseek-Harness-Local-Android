# 自举脚本补齐 loader（负对照证明门禁能抓到过期二进制）

日期：2026-12-09　设备：模拟器 emulator-5570（x86_64 / SDK 34 / uid 2000）

## 一、修的是什么

上一轮加 R8 门禁时踩到一个假红：**门禁跑的是设备上的旧 `libld.so`（协议 v1），而新产物叫 `libld5.so`**。
根因有两层：

| 层 | 问题 |
|---|---|
| 1 | `bootstrap_device.sh` 的清单里**根本没有 loader** —— 它只推 usbinder / 渲染探针 / dex / init 配置 |
| 2 | `r8_fdpass_gate.sh` 默认读 `files/libld.so`（旧名），新产物在不同名字下 |

第 2 层上轮已修（门禁加 `LOADER` 参数 + 版本断言）；这轮补第 1 层。

## 二、改了三处

| 位置 | 改动 |
|---|---|
| 新增 `1b/5` 步 | 从 `dsh-linux-runtime/build/libdsh_alpine-$ABI.so` 复制到 `$OUT/libld5.so` |
| `declare_manifest()` | 加一行 `add libld5.so "$1/libld5.so"` |
| 门禁脚本清单 | 加入 `r8_fdpass_gate.sh`，并 push 为 `/data/local/tmp/r8gate.sh` |

### 2.1 一个插入位置的失误

第一次我把 `add` 写在了 `declare_manifest` **外面**，参数顺序也反了（先哈希后名字，而 `add` 的定义是 `add NAME SRC`）。
结果清单里完全没有 `libld5.so`：

```
$ grep libld5 manifest.sha256
（空）
```

而脚本照样打印 `OK libld5.so` —— 那是**复制那一步**的输出，不是推送校验的输出。

**两个不同的「OK」被我当成了同一件事。** 修法是把它加进 `declare_manifest()` 内部，跟其他 13 个条目同一套写法。

## 三、实测

```
== 1/5 重建 usbinder（broker / server / client / shim）
== 1b/5 复制 loader（协议 v2）
  OK   libld5.so (70128 字节)
== 2/5 交叉编译渲染探针 …
== 5/5 推送 + 校验
  …
  OK   libld5.so          ← 这次是真的走推送校验
BOOTSTRAP_RESULT=PASS
```

清单确认：

```
libld5.so  E:/tmp/boot-x86/libld5.so   （sha256 61e5aae9…）
```

设备侧哈希一致：

```
61e5aae9c1ac42b0d7a822bd00fcaafdbb8ffe4e3d4e73fd4fc54980361133fe  /data/local/tmp/libld5.so
61e5aae9c1ac42b0d7a822bd00fcaafdbb8ffe4e3d4e73fd4fc54980361133fe  files/libld5.so
```

随后总门禁：

```
PRECHECK_OK
A=PASS  B=PASS  C=PASS  D=PASS
DELIVERABLE_GATE=PASS
```

## 四、负对照（这轮最重要的验证）

**把设备上的 `libld5.so` 故意换成旧的 `libld.so`（协议 v1）**，再看门禁是否真的能抓到：

```
$ run-as … cp files/libld.so files/libld5.so
93684b99…  files/libld5.so     ← 哈希变了，是旧版

$ sh /data/local/tmp/deliverable_gate.sh
PRECHECK_OK
A=PASS  B=PASS  C=PASS
R8_GATE PASS=2 FAIL=8 TOTAL=10     ← ★ D 组红
D=FAIL
DELIVERABLE_GATE=FAIL
```

**关键在 `PRECHECK_OK`**：PRECHECK 只看文件**存不存在**，不检查**内容对不对**。
所以过期二进制能过 PRECHECK，必须靠 D 组里那条 `loader speaks protocol v2` 才能抓到。

恢复正确 loader后：

```
R8_GATE PASS=10 FAIL=0 TOTAL=10
D=PASS
DELIVERABLE_GATE=PASS
```

## 五、这轮暴露的判据层次

```
PRECHECK        文件存不存在        过期二进制能过
D 组第 3 项     协议版本对不对      ★ 过期二进制在这里被抓
D 组第 5 项     映射关系对不对      目标号错被抓
```

**三层各管一件事，缺一层就有盲区。**
## 六、方法学

| # | 收获 |
|---|---|
| 1 | **「同一句话出现两次」要分清是哪一步打的**。`OK libld5.so` 在复制步和推送校验步都会出现，我把它当成了推送成功 |
| 2 | **前置自检只能查存在性**，查不了内容新鲜度。**内容校验必须另外做**，否则「文件在但是旧的」永远漏网 |
| 3 | **负对照要真的动手改坏**。这轮把 loader 换成旧版，才证明 D 组第 3 项真的在工作（而不是「反正都是绿的」）|
| 4 | 自举脚本的输出里，**每一步都应该能单独定位**。`1/5`、`1b/5` 这种编号就是在区分「哪一步的 OK」 |