#!/usr/bin/env python3
"""给 @deepseek-ai/dsh-client-connection 的「同源栅栏」打一条 Android 兼容补丁（单一真源）。

输入自动识别：目录（CI 阶段，runtime 已解压）或 .zip（本地改包）。

## 为什么需要（2026-12-14，自带内核 GeckoView + DSH 0.3 实测）

0.3 的 isTrustedApiRequest() 在 Host 白名单之后还有两道浏览器标记判断：

    if (header(request.headers, "sec-fetch-site") === "cross-site") return false;
    const origin = header(request.headers, "origin");
    if (origin === void 0) return true;

系统 WebView（Chrome）的 loadUrl 把导航标成 none，所以主包一直没问题；
GeckoView 的 session.loadUri() 没有 initiator，它把每次 native load 都标成
cross-site。于是引擎首页请求在栅栏处被拒 -> 403 forbidden，连 token 交换都没
机会发生。实测请求头（引擎内只读探针取得，随后移除）：

    {"href":"/?token=...","host":"127.0.0.1:3080","sfs":"cross-site","sfm":"navigate",
     "cookieNames":"dsh-auth-...","originPresent":false}

Host 是环回、Origin 根本不存在、cookie 已经在手上，唯一越界的就是
sec-fetch-site。先在同一个 origin 载匿名页做 primer 也无效（GeckoView 仍然标
cross-site），所以只能在栅栏这一侧窄化。

## 修法（窄化，不放宽整条防线）

只有当请求带 cookie 头时，才允许 cross-site 继续走后面的判定：

- 外站页面发起的 cross-site 请求拿不到引擎的 auth cookie（SameSite=Strict），
  仍在同一行被拒 —— 栅栏本来要挡的「无凭据打本机端口 / DNS rebinding」不变。
- 带 cookie 的请求不会因此被信任：cookie 的 HMAC 仍由 connection.authentication
  校验，伪造的 cookie 得到 401 而不是放行。
- Host 仍须是环回 / trustedHosts / bind 地址之一，前置条件没动。

锚点按 0.3 形态匹配（0.2.x 的 header$1 形态不同，不适用）；命中 0 或 >1 都 fail-fast。
"""

from __future__ import annotations

import os
import shutil
import sys
import zipfile

TARGET_MEMBER = "lib/node_modules/@deepseek-ai/dsh-client-connection/lib/index.js"
MARKER = "[dsh-android: cross-site fence]"

ANCHOR = '\tif (header(request.headers, "sec-fetch-site") === "cross-site") return false;'

PATCHED = (
    '\t// ' + MARKER + ' 浏览器无法把 native load 标成 same-origin 时（GeckoView 恒标\n'
    '\t// cross-site），只有【导航（sec-fetch-mode=navigate）+ 无 Origin + 带 cookie 头】\n'
    '\t// 才继续走后面的 Host/签名校验；外站发起的子资源/fetch/表单/带 Origin 的跨站请求\n'
    '\t// 仍在此被拒（审查 2026-12-15：原条件对任意带 cookie 的 cross-site 放行偏宽）。\n'
    '\tif (header(request.headers, "sec-fetch-site") === "cross-site" &&\n'
    '\t\t\t(header(request.headers, "sec-fetch-mode") !== "navigate" ||\n'
    '\t\t\t header(request.headers, "origin") !== void 0 ||\n'
    '\t\t\t typeof header(request.headers, "cookie") !== "string")) return false;'
)


def patch_text(text: str) -> tuple[str, list[str]]:
    """应用替换，返回 (新文本, 已应用标记)。已打过的跳过。"""
    if MARKER in text:
        # 幂等断言：标记在但补丁体不完整（被部分覆盖/上游改回）必须重打或报错。
        if PATCHED in text:
            return text, ["already patched"]
        raise SystemExit(
            "错误：发现 " + MARKER + " 标记但补丁体不完整 —— 上游已改或文件被部分覆盖，需人工核对"
        )
    count = text.count(ANCHOR)
    if count != 1:
        raise SystemExit(
            "错误：同源栅栏锚点出现 %d 次（期望 1）—— 上游形态变了？" % count
        )
    text = text.replace(ANCHOR, PATCHED, 1)
    return text, ["cross-site fence: allow with cookie"]


def patch_file(path: str) -> bool:
    with open(path, "r", encoding="utf-8", newline="") as f:
        original = f.read()
    updated, applied = patch_text(original)
    if updated == original:
        print("  client-connection: 已是补丁形态（%s）" % ", ".join(applied))
        return False
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(updated)
    print("  client-connection: 已打补丁 -> %s" % ", ".join(applied))
    return True


def patch_dir(root: str) -> None:
    target = os.path.join(root, TARGET_MEMBER)
    if not os.path.isfile(target):
        raise SystemExit("错误：找不到 " + target)
    patch_file(target)


def patch_zip(zip_path: str, backup_dir: str | None) -> None:
    with zipfile.ZipFile(zip_path, "r") as z:
        try:
            data = z.read(TARGET_MEMBER)
        except KeyError:
            raise SystemExit("错误：zip 内找不到 " + TARGET_MEMBER)
        text = data.decode("utf-8")
        updated, applied = patch_text(text)
        if updated == text:
            print("  client-connection: 已是补丁形态（%s）" % ", ".join(applied))
            return
        if backup_dir:
            os.makedirs(backup_dir, exist_ok=True)
            shutil.copy2(zip_path, os.path.join(backup_dir, os.path.basename(zip_path)))
            print("  备份 -> " + backup_dir)
        tmp = zip_path + ".tmp"
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as out:
            for info in z.infolist():
                if info.filename == TARGET_MEMBER:
                    out.writestr(info, updated.encode("utf-8"))
                else:
                    out.writestr(info, z.read(info.filename))
    os.replace(tmp, zip_path)
    print("  client-connection: 已打补丁 -> %s" % ", ".join(applied))


def main(argv: list[str]) -> int:
    backup_dir = None
    targets: list[str] = []
    i = 1
    while i < len(argv):
        arg = argv[i]
        if arg == "--backup-dir":
            i += 1
            backup_dir = argv[i]
        else:
            targets.append(arg)
        i += 1
    if not targets:
        print(__doc__)
        return 2
    for target in targets:
        print("client-connection @ " + target)
        if os.path.isdir(target):
            patch_dir(target)
        elif os.path.isfile(target) and target.lower().endswith(".zip"):
            patch_zip(target, backup_dir)
        else:
            raise SystemExit("错误：既不是目录也不是 zip -> " + target)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
