# 推送前自查：381 个本地提交要发出去之前，先零成本取证

日期：2026-12-10

## 缘起

`git rev-list --count origin/HEAD..HEAD` = **381** —— 本地 381 个提交没推送，远端停在 `a2427ecc`。
推送是对外发布，属不可逆方向的动作（内容一旦公开就收不回），所以先做只读自查。

## 工具 `scripts/check-push-safety.sh`

```sh
bash scripts/check-push-safety.sh
```

只读本地 git 索引，不联网、不改仓库。三项：

| 项 | 判据 |
|---|---|
| 敏感文件名 | `.env` / `*.keystore` / `*.jks` / `id_rsa` / `id_ed25519` / `*.p12` / `*.pem` / `credentials*` / `secrets.*` |
| token 模式 | `ghp_*` / `sk-*` / `AKIA*` / `xox[baprs]-*` |
| 超大文件 | >10MB 仅提醒，不判失败 |

## 本次结果

```
== 1) 敏感文件名        none
== 2) token 模式         none
== 3) 超大文件           BIG 38.1MB docs/promo/video/voice/narration.wav（提醒，不算失败）
PUSH_SAFETY=PASS
```

结论：**没有发现不该入库的凭据**。唯一值得留意的是 38MB 的旁白 wav，已在仓库里存在多时，本次不动。

## 负对照

造一个 `.env.test-secret`（内含假 `ghp_...`）并 `git add -f`，再跑：

```
== 1) 敏感文件名
  HIT  .env.test-secret
== 2) token 模式
  HIT  .env.test-secret
PUSH_SAFETY=FAIL
```

两项都命中、`rc=1`；随后 `git rm --cached` + 删除文件，复跑回到 `PASS`，索引无残留。

## 仍未做的事

**没有推送**。推送需要明确授权：目标远端是公开仓库，381 个提交的可见性变化不可撤回。
已做的只是把「推之前该看什么」变成一条可重复执行的命令。
