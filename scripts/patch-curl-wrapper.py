#!/usr/bin/env python3
"""把修好的 curl 包装器写入 runtime.zip，并给 bin/ 下的 node 包装器补 LD_LIBRARY_PATH。

## 为什么需要这个脚本（v1.2.100）
runtime.zip 由 collect-termux-runtime.sh 从 Termux 仓库收集生成；其中 `bin/curl`
是脚本包装器（系统 curl 链接了坏掉的 OpenSSL，故改用 node fetch 实现）。
两处缺陷由 AI 自查发现：

1. **参数面太窄**：只认 `-o/-X/-H/-d/--max-time`。
   agent 常用的 `-m 5`（防挂死）被静默忽略 → 请求可能永久挂住；
   `-i`（看响应头）、`-f`（4xx/5xx 非零退出）也没有。
2. **缺 LD_LIBRARY_PATH**：包装器用 `exec "$(dirname "$0")/node"` 调 node，
   而 node 是动态链接的 bionic 二进制。引擎子进程本来就带这个环境变量，
   所以「在引擎里跑 bash 再 curl」能用；但闸门脚本、独立调用、AI 直接
   `screen -c` 类场景没有它 → `CANNOT LINK EXECUTABLE ... libz.so.1 not found`。

垫片内容**不内联**，唯一真源是 `scripts/shims/curl`；collect-termux-runtime.sh
直接从同一个文件装进 runtime，本脚本则用于**给已产出的 runtime.zip 打补丁**，
避免为了一个脚本改动重跑整条收集流程。两边读同一份文件，不会再漂移。

## 用法
    python scripts/patch-curl-wrapper.py <runtime.zip> [更多 runtime.zip...]
"""
import io
import os
import shutil
import sys
import zipfile

BS = chr(92)  # 反斜杠

# 垫片唯一真源：scripts/shims/curl（不在这里内联第二份）。
#
# 2026-11-28 用户反馈 657df09de6bf 就是"两份副本漂移"造成的：本文件那份修了，
# collect-termux-runtime.sh 内联的那份漏改，而 CI 只跑 collect —— 修好的垫片
# 一版都没发出去。现在两边都从同一个文件读。
SHIM_CURL_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "shims", "curl")


def shim_curl_src() -> str:
    with io.open(SHIM_CURL_PATH, encoding="utf-8") as f:
        return f.read()

NODE_EXEC_OLD = 'exec "$(dirname "$0")/node"'
NODE_EXEC_NEW = (
    'PREFIX="$(cd "$(dirname "$0")/.." && pwd)"' + "\n"
    'export LD_LIBRARY_PATH="$PREFIX/lib:$PREFIX/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"' + "\n"
    'exec "$(dirname "$0")/node"'
)


def patch(zip_path: str) -> None:
    zin = zipfile.ZipFile(zip_path)
    items = [(i, zin.read(i.filename)) for i in zin.infolist()]
    zin.close()
    shutil.copy2(zip_path, zip_path + ".bak")

    touched = []
    out = []
    for info, data in items:
        name = info.filename
        if name == "bin/curl":
            data = shim_curl_src().encode()
            touched.append("bin/curl (replaced)")
        elif name.startswith("bin/") and name.count("/") == 1 and not info.is_dir():
            try:
                txt = data.decode("utf-8")
            except UnicodeDecodeError:
                txt = None
            if txt and NODE_EXEC_OLD in txt and "LD_LIBRARY_PATH" not in txt:
                data = txt.replace(NODE_EXEC_OLD, NODE_EXEC_NEW).encode()
                touched.append(name + " (+LD_LIBRARY_PATH)")
        out.append((info, data))

    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zout:
        for info, data in out:
            zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
            zi.compress_type = info.compress_type if not info.is_dir() else zipfile.ZIP_STORED
            zi.external_attr = info.external_attr
            zi.internal_attr = info.internal_attr
            zi.create_system = info.create_system
            zi.comment = info.comment
            zout.writestr(zi, data)

    print(f"{zip_path}:")
    for t in touched:
        print("  " + t)


def verify(zip_path: str) -> bool:
    """校验写进去的 bin/curl 与规范垫片**逐字节一致**。

    只查关键字是不够的：旧实现就靠几个关键字判定「修复=OK」，而盘上那份
    与规范文件其实是两份漂移的副本（657df09de6bf 的教训）。字节相等才可信。
    """
    with zipfile.ZipFile(zip_path) as z:
        d = z.read("bin/node")[:64]
        arch = {0x3E: "x86-64", 0xB7: "arm64"}.get(int.from_bytes(d[18:20], "little"), "?")
        got = z.read("bin/curl")
        want = shim_curl_src().encode()
        links = sum(1 for n in z.namelist() if (z.getinfo(n).comment or b"").startswith(b"LINK:"))
    ok = got == want
    print(f"  校验: 架构={arch} 去重条目={links} curl 垫片={'一致' if ok else '不一致'}")
    if not ok:
        print(f"    bin/curl 与 {SHIM_CURL_PATH} 不一致（{len(got)} vs {len(want)} 字节）")
    return ok


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    all_ok = True
    for path in sys.argv[1:]:
        patch(path)
        all_ok &= verify(path)
    sys.exit(0 if all_ok else 1)
