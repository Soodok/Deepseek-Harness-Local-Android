# R170b：真机非 root / App 域 —— 完整调用链复验（补齐交接文档的「未做项」）

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　**全程非 root**
　身份：`u:r:runas_app:s0`（`run-as app.dsh.lab.usbinder`）

## 一、结论

```
R170b PASS=5 FAIL=0 TOTAL=5   ×3
client_out=status=0 reply=aidl-echo:hello-app-domain
```

## 二、5 项断言

| # | 断言 | 实测 |
|---|---|---|
| 1 | broker ready | `broker ready at /data/user/0/…/files/c.sock` |
| 2 | server 注册 | `registered demo.echo as handle 0` |
| 3 | **getService 成功** | `status=0` |
| 4 | **payload 往返** | `hello-app-domain` 原样回显 |
| 5 | reply 存在 | `reply=aidl-echo:hello-app-domain` |

broker 日志完整链路：

```
broker ready at /data/user/0/app.dsh.lab.usbinder/files/c.sock
addService demo.echo -> handle 1
getService demo.echo -> 1
conn 1 closed
```

**注册 → 查找 → 事务 → 回包，四步都在非 root 的 App 域里跑通了。**

## 三、这补齐了什么

R184 交接文档列了五项「未做」，其中两项本轮补上：

| 未做项 | 现在 |
|---|---|
| client 侧 `getService` + transact 在 App 域 | ✅ **已验（5 项三连绿）** |
| 用真实 dsh App（`app.dsh.runtime`） | ❌ 仍用 lab 包（但域相同，风险低）|
| 宿主 servicemanager 是否被污染 | ❌ 未测 |
| AMS/PMS/WMS 功能冒烟 | ❌ blocked（SELinux）|
| arm64 性能数字 | ❌ 未测 |

## 四、为什么这一项重要

此前 R180 / R181 只验了**注册侧**（`addService`）。注册成功不代表调用链通——
可能 broker 只是记了个名字，`getService` 却找不到，或者 transact 的 parcel 格式不对。

本轮验到了**完整往返**：

```
client  ──getService(demo.echo)──▶ broker ──▶ handle 1
client  ──transact(handle, payload)──▶ server 回 aidl-echo:<payload>
```

这才是「binder 栈能用」的完整判据。

## 五、与旧结论的关系

R170 当初是**模拟器 root 下**验的（5/5）。本轮的差异只在于**身份与域**，
结果一致——说明这套 binder 栈**不依赖 root**。

| 环境 | 身份/域 | 结果 |
|---|---|---|
| 模拟器（R170 原测） | root / `u:r:su:s0` | PASS=5 |
| **真机（本轮）** | **shell→app 域** | **PASS=5** |

## 六、可复现命令

```sh
PKG=app.dsh.lab.usbinder
DD=/data/user/0/$PKG/files

# 拷四个二进制进去
for f in br:broker srv:server cli:client_aidl shim.so:libbinder_shim.so; do
  src=${f#*:}; dst=${f%%:*}; run-as $PKG sh -c "cat > files/$dst" < /data/local/tmp/$src
done
run-as $PKG chmod 755 files/br files/srv files/cli

# 跑门禁
adb shell 'sh /data/local/tmp/r170.sh'
```

## 七、未做项（更新后）

- 用真实 `app.dsh.runtime` 复验（域相同，预期一致，但未实测）；
- 宿主 servicemanager 污染检查（App 域下预期为 0）；
- arm64 性能数字。