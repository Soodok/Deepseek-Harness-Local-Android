# 第三条常驻规则：本地化文案断言（过严 → 假红）

日期：2026-12-10

## 问题

今天真机上 `app_name` 断言红了：

```sh
ck m7_appctx "$o8" 'Basic Daydreams'
```

中文 ROM 上同一个资源解析出的是「基本互动屏保」，于是同一条判据在两种语言下结论相反。
**这是假红**（判据过严），与之前修的假绿（过宽）方向相反。

## 规则

```awk
# 两个首字母大写的英文词 = 产品名/UI 文案，很可能被本地化
if (pat ~ /[A-Z][a-z]+ [A-Z][a-z]+/) {
  printf "LOCALIZED %s:%d  pattern=[%s]\n", FILENAME, NR, pat;
}
```

为什么不误报常见串：

| 串 | 是否命中 | 原因 |
|---|---|---|
| `Basic Daydreams` | ✅ | 两个词都首字母大写 |
| `Linux version` | ❌ | 第二个词小写 |
| `Directory not empty` | ❌ | 同上 |
| `BIND returned OK` | ❌ | 同上 |

## 接入

`check-assertion-quality.sh` 把 `LOCALIZED` 也视为失败（当前无豁免）：

```
PIPE_IF_TRAPS=0
LOCALIZED_TEXT=0
ASSERT_QUALITY=PASS
```

## 三态

| 状态 | 结果 |
|---|---|
| 规则自检（合成一行 `ck demo "$o1" 'Basic Daydreams'`） | `LOCALIZED -:1 pattern=[Basic Daydreams]` |
| 正例（常驻门禁） | `LOCALIZED_TEXT=0`、`PASS` |
| 负对照（向 m3 末尾注同一条） | `LOCALIZED m3_matrix.sh:83`、`LOCALIZED_TEXT=1`、`FAIL unexpected=2` |
| 还原 | `PASS` |

## 现在三条规则的分工

| 规则 | 方向 | 拦的是 |
|---|---|---|
| `REVIEW`（弱断言） | 过宽 → **假绿** | 裸词匹配，错误信息也能命中 |
| `PIPE_IF`（管道陷阱） | 判据取值错 → **假绿** | `if VAR=$(cmd \| foo)` 判的是 foo 的退出码 |
| `LOCALIZED`（文案断言） | 过严 → **假红** | 断言本地化文案而非资源 ID |

三条都在 `scripts/check-assertion-quality.sh` 里，进 CI 后裸词、管道、文案任一类进主干即红。
