#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""端点目录源码的统一读取入口（v1.6.x 拆分后，2026-12-04）。

## 为什么需要它
拆分前目录数据全在 `engine/EndpointCatalog.kt` 一个文件里，探针与脚本都是
按路径直读。拆成 `EndpointCatalog.kt` + `engine/catalog/*.kt` 九个数据文件后，
只读主文件会漏掉全部 178 条端点 —— 探针里的「字符串在不在」断言会集体假红，
而按新路径逐个改 13 个探针又容易改漏。

所以这里提供一个**只读拼接**：主文件在前（逻辑、SYNONYMS、帮助渲染），
数据文件在后（GROUPS 的 23 个分组），拼成一整段源码文本，
和拆分前的单文件内容等价（顺序即原来的 GROUPS 拍平顺序）。

## 用法
    from _catalog_src import read_catalog
    catalog = read_catalog()          # 代替 read(EndpointCatalog.kt)

探针从 `scripts/probes/` 直接运行，`sys.path[0]` 就是本目录，无需额外设置。
"""

import io
import os

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
JAVA = os.path.join(ROOT, "app", "src", "main", "java", "app", "dsh", "mobile")
ENGINE = os.path.join(JAVA, "engine")
MAIN = os.path.join(ENGINE, "EndpointCatalog.kt")
DATA_DIR = os.path.join(ENGINE, "catalog")


def data_files():
    """按固定顺序返回目录数据文件（与 EndpointCatalog.GROUPS 的委托顺序一致）。"""
    order = [
        "PerceptionEntries.kt",
        "RadioEntries.kt",
        "ScreenInteractionEntries.kt",
        "PrivilegedEntries.kt",
        "ScreenActionEntries.kt",
        "TaskHandoffEntries.kt",
        "MemoryEntries.kt",
        "SelfInspectionEntries.kt",
        "UserDataEntries.kt",
    ]
    return [os.path.join(DATA_DIR, n) for n in order]


def read_catalog():
    """主文件 + 九个数据文件的拼接文本（等价于拆分前的单文件内容）。"""
    parts = []
    for p in [MAIN] + data_files():
        if os.path.isfile(p):
            parts.append(io.open(p, encoding="utf-8", errors="replace").read())
    return chr(10).join(parts)


def read_data_only():
    """只要数据段（不含 EndpointCatalog 的逻辑与注释）。"""
    parts = []
    for p in data_files():
        if os.path.isfile(p):
            parts.append(io.open(p, encoding="utf-8", errors="replace").read())
    return chr(10).join(parts)
