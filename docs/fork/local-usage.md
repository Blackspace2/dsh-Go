# 本 fork 的改动：使用统计只发到本机，且默认关闭

上游会把匿名使用统计发到 `https://go.dshtui.com/api/usage/v1`（v4 同源）。
这个 fork 改成发到本机的一个收集器，默认不收集；手机连不上这台机器时，什么都不统计、也不留在手机上。

## 端点

| 位置 | 说明 |
| --- | --- |
| `app/lib/usage/usage_net.dart` | `_localUsageOrigin` 默认 `http://192.168.10.153:8787`，`--dart-define=DSH_USAGE_ORIGIN=http://HOST:PORT` 改地址；`--dart-define=DSH_USAGE_ENDPOINT=...` 直接换整个端点（支持任意 HTTPS，或局域网的明文 HTTP） |
| `app/android/app/src/main/res/xml/network_security_config.xml` | 明文 HTTP 只放行 `127.0.0.1`、`localhost`、收集器的地址；换地址要同时改这一行，否则 Android 会拒绝明文请求 |

## 收集器

```bash
node tooling/local-usage-server.mjs          # 0.0.0.0:8787，数据写到 data/
HOST=0.0.0.0 PORT=8787 DATA_DIR=./data node tooling/local-usage-server.mjs
```

- `GET /health`：唯一被 app 当作“可达”的信号。停掉这个进程，app 就停止统计。
- `POST /api/usage/v1`、`POST /api/usage/v4`：每次一条 JSON 行追加到 `data/usage-v1.jsonl`、`data/usage-v4.jsonl`，回 `204`。
- 文件是纯文本，可以直接看、`grep`、删。

## 行为变化

- 默认关闭：`usage_stats_enabled` 缺省为 `false`，第一次安装不会上报任何东西。
- 关闭时什么都不统计：以前 Android 版即使关掉开关也发一条日活（v4 的 `base` 行），现在不发了。
- 可达性：每次冷启动/回到前台先 `GET /health`；失败就把待发的日子丢掉，不缓存等在手机上。
- 端点白名单：明文 HTTP 只接受 loopback、RFC 1918、169.254、`.local`。

## 打包

`bash tooling/build-apk.sh --no-companion` 会走原来的流程（需要 Linux x86_64 才能重建 runtime）。
在 macOS 上可以先用官方 APK 回填 runtime：

```bash
bash tooling/import-runtime-from-apk.sh ~/dev/dsh-go-1.5.0-arm64.apk
cd app && flutter build apk --release --flavor arm64 --target-platform android-arm64 \
  --build-name 1.5.0 --build-number "$(python3 ../tooling/build_number.py)" \
  --dart-define=DSH_APP_VERSION=1.5.0+$(python3 ../tooling/build_number.py) \
  --dart-define=DSH_USAGE_ORIGIN=http://192.168.10.153:8787
```

## 测试

`test/usage` 已按新契约重写（旧契约的用例删掉了）：

```bash
cd app
export PATH=/tmp/shim:$PATH                       # 见下：本机 SDK 27 的 tapi 问题
export DSH_TEST_FONT_DIR=$HOME/.cache/dsh-test-fonts
flutter test test/usage
```

- `usage_stats_test.dart`：默认关闭（不统计、不发、不存、连收集器都不探）；打开后 v1+v4 都发，关掉后一条不发；收集器不可达时不计数、不发、不留；可达时记下的那天在不可达后丢弃。
- `usage_e2e_test.dart`：真 socket（`HttpOverrides.global = null`），一条 `/health` 探测 + 一天一条 POST，无 cookie。
- `usage_ui_test.dart`：欢迎页与设置页的开关默认关；开关的排版/字号/语义断言保留。
- `usage_upgrade_notice_test.dart` 和它的两张 golden 已删：那条“升级提示”只在统计打开时才会弹，改成默认关闭后就永远不会出现，用例没有意义了。
- `goldens/en_welcome_light.png` 在本机（macOS）重新生成过，字体渲染与上游 Linux 生成的版本有 1.9% 像素差；上游 CI 若要跑 golden，需要在 Linux 上再生成一次。

本机 macOS 跑测试的两个前置条件（与代码无关）：

1. CLT 的 clang 21 配 SDK 27 会让 AOT/hook 编译报 `tapi error: malformed file … libSystem.B.tbd: unknown architecture arm64e.x1-macos`。用一个垫片把 `xcrun --show-sdk-path` 固定到旧 SDK 即可：`/tmp/shim/xcrun` 里对 `--show-sdk-path` 输出 `/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk`，其余转发给真 `xcrun`。
2. 测试字体：`test/support/test_fonts.dart` 要 Noto Sans CJK 的 Regular/Bold/Light；用 `DSH_TEST_FONT_DIR=$(...)` 指到放好字体的目录。

## 代码放在自己的 GitHub 上

这个 fork 的 `origin` 是你自己的仓库（`git@github.com:Blackspace2/dsh-Go.git`，GitHub 上的 fork 关系指向 `ccch1mneyyy/dsh-Go`），`upstream` 是官方。

```bash
git remote -v
# origin    git@github.com:Blackspace2/dsh-Go.git
# upstream  git@github.com:ccch1mneyyy/dsh-Go.git
```

`main` 上的两个提交就是本 fork 的改动（`feat(usage)…`、`test(usage)…`），之后官方发布新版本时：

```bash
bash tooling/sync-upstream.sh          # 列出官方新增 → 问你要不要合 → 合完问要不要推
bash tooling/sync-upstream.sh --yes    # 直接合 + 推（适合 cron / 无人值守）
```

不跑脚本也行：

```bash
git fetch upstream --tags
git log --oneline HEAD..upstream/main        # 官方新增了什么
git merge --no-edit upstream/main            # 合进来
cd app && flutter test test/usage            # 我们改过的部分
git push origin main
```

冲突通常出在我们改过的那几个文件（`app/lib/usage/*`、`app/test/usage/*`、`network_security_config.xml`、`usage_{zh,en}.arb`）；上游 1.5.0→1.6.1 没碰 `app/lib/usage` 和 `app/test/usage`，所以第一次合并是干净的。

## 更新：手机自己拉新包

这个 fork 打出去的包不再问官方的更新源。构建时把清单地址钉在自己的机器上：

```bash
bash tooling/build-local.sh                       # 默认 http://192.168.10.153:8787
DSH_LOCAL_ORIGIN=http://192.168.1.20:8787 bash tooling/build-local.sh   # 换了网段
```

它等于 `tooling/build-apk.sh` 加上三个 define：

- `DSH_UPDATE_FEED=<origin>/update/update.json` —— 唯一被询问的清单；
- `DSH_UPDATE_FEED_ONLY=1` —— 官方清单、GitHub API、dl.dshtui.com 副本、ghfast/gh-proxy 加速器一律不问（它们的包是官方签名，装不上，只会弹一个装不了的“有更新”）；
- `DSH_USAGE_ORIGIN=<origin>` —— 使用统计的收件箱。

发一版（签好名、写好清单、放到 `data/update/`）：

```bash
bash tooling/build-local.sh                # 1. 出新包（versionCode = 构建分钟）
bash tooling/publish-update.sh --notes "改了什么"   # 2. 签名 + 发布
node tooling/local-usage-server.mjs        # 3. 开着它（收集器 + 更新源，同一个端口）
```

手机上：设置 → 关于 →「检查更新」；「自动检查更新（每天一次）」默认开着，家里 Wi-Fi 下一天内会自己弹。点更新 → 下载（带 Range 断点）→ 系统装一次 → 数据和登录状态都在。

三条约束，破一条就得卸载重装（数据没了）：

1. **签名不变**：所有包都用 `~/.android/debug.keystore`。这个文件备份好，丢了就等于换了把钥匙。
2. **包名不变**：`io.github.ccch1mneyyy.dsh_app`（`--side` 测试包是另一个包名，装不上替换）。
3. **versionCode 只增不减**：`tooling/build_number.py` 用构建分钟，天然递增；不要手写更小的 `-n`。

不在家（连不上这台 Mac）时：清单取不到 → 什么都不提示，也不会有任何流量发往官方更新源。

### 放到 GitHub Releases（本地不占空间）

APK 220MB 上下，攒几版就是 1GB。改成放自己 fork 的 release，手机直接去 GitHub 拉，本机只留构建产物：

```bash
# 1. 打包时就钉住 GitHub 上的清单地址（一次钉死，之后每版都一样）
DSH_UPDATE_FEED=https://github.com/Blackspace2/dsh-Go/releases/latest/download/update.json \
  bash tooling/build-local.sh --no-companion

# 2. 签名 + 建 release + 上传 APK 和 update.json，然后删掉本地那两份
bash tooling/publish-update.sh --github --clean --notes "改了什么"
```

`--github` 直接调 GitHub 的 REST API（用 `gh auth token` 取令牌），不经过 `gh release create`：后者会用 git 推 tag，而带 workflows 的仓库要求令牌额外有 `workflow` 权限，等于每次改权限都得再授权一次。走 API 时 tag 由服务端创建，一次 `gh auth login` 之后所有发布都不再需要人工。release 用 `make_latest`，所以 `releases/latest/download/...` 永远指向最新一版，清单里的 APK 用相对名，正好解析成同目录的资产。`--clean` 把 `data/update/` 里的 APK 和清单删掉——空间只在 GitHub 上。

下载不走 GitHub 直连：`DSH_UPDATE_FEED_ONLY` 只砍掉了加速器的**清单**，`ghfast.top` / `gh-proxy.com` 仍会改写 github.com 的下载 URL（`UpdateSources.downloadUrls`），所以手机在家在外都能拉。

代价：fork 是 public，release 里的 APK 谁都能下（源码本来就公开，里面没有你的会话数据）。想收回去就在网页或 `gh release delete <tag> --cleanup-tag` 删掉那一版。

旧版本攒多了可以批量清：`gh release list` 看，`gh release delete <tag> --cleanup-tag` 删。

### 一条命令发版

```bash
bash tooling/release.sh --notes "改了什么"
```

做的事情就是上面那些：按 GitHub 清单地址打 release 包（`--no-companion`，除非设了 `DSH_COMPANION_PACK`）→ 用 debug 钥匙签名 → 建 release 传 APK + `update.json` → 校验 `releases/latest/download/update.json` 返回 200 → 删掉 `data/update/` 里的本地副本。全程不需要再授权（`gh auth login` 一次即可），也不会在本地留 220MB 的包。
