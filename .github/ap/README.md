# AP 同步

fork 的补丁版本每天自动跟上上游、构建、发布。入口是 `.github/workflows/ap-sync.yml`，逻辑都在本目录的脚本里。

## 分支与通道

| 分支 | 内容 | 谁写 |
| --- | --- | --- |
| `Alpha` | 和上游 Alpha 完全一致 | 同步（fast-forward） |
| `ap/Alpha` | 上游 Alpha + 补丁 | 你写补丁；同步时 rebase 并 force push |
| `ap/stable` | 上游最新正式标签 + 同一组补丁 | 同步（force push） |

补丁 = `upstream/Alpha..origin/ap/Alpha` 的提交，所以 `ap/Alpha` 上只能放补丁，不要合并别的东西。

- alpha 通道构建 `ap/Alpha`，release tag `alpha-ap.<YYYYMMDD>.<N>`，prerelease。
- stable 通道构建 `ap/stable`，上游标签只认 `^v\d+\.\d+\.\d+$`，release tag `<上游标签>-ap.<YYYYMMDD>.<N>`，设为 latest。
- 每个 release 带 `ap-release.json`（`channel, version, upstreamRef, upstreamSha, patchIds, builtSha`）、五个平台的 `.gz` 和覆盖它们的 `SHA256SUMS`。

## 什么时候构建

通道当前的 (上游基点 sha, 补丁 patch-id 列表) 和最近一次已发布 release 的 `ap-release.json` 不同才构建；手动运行勾选 `force` 则无条件构建。
patch-id 只看 diff 内容，rebase 不会改变它。判断只读当前状态，不记“上次做到哪”，所以任何一步中途失败，重跑都会收敛。

## 文件

| 文件 | 作用 |
| --- | --- |
| `ap-sync.sh` | 参数是 `alpha` 或 `stable`。取远端、rebase 补丁、决定要不要构建、推送、分配 tag、冲突时开 issue、成功时关 issue |
| `gh-real.sh` | 所有 GitHub API 调用（查 release、开关 issue），测试里整体换成 `test/fake-gh.sh` |
| `build.sh` | 构建一个平台，参数和上游 Makefile 一致 |
| `release.sh` | 补 `SHA256SUMS` 和 `ap-release.json`，先建草稿、传完资产再发布，重跑安全 |
| `test/run.sh` | 本地测试，不碰网络和真实 GitHub |
| `../workflows/ap-channel.yml` | 一个通道的流水线：plan，verify，build（5 平台矩阵），release |

## ap-sync.sh 的退出码

| 码 | 含义 |
| --- | --- |
| 0 | 成功（含“无需构建”） |
| 2 | 用法或环境错误 |
| 10 | 补丁冲突：已开或追加 `ap-sync` issue，没有推送任何东西 |
| 11 | fork 的 Alpha 不是上游 Alpha 的祖先（上游改写了历史），要手动处理 |
| 12 | 推送失败（被拒绝，或同步期间你推了新的 ap/*） |
| 13 | origin 上还没有 `ap/Alpha` |

## 首次启用

1. fork 的 Settings, General, Features 里打开 Issues（fork 默认关闭；关闭时冲突仍以退出码 10 失败，只是开不了 issue）。
2. 把 `ap/Alpha` 推到 fork：`git push origin ap/Alpha`。
3. Actions 页手动运行 `AP Sync`，先选 `channel=alpha` 看一遍，再选 `both`。

## 本地验证

```sh
.github/ap/test/run.sh
shellcheck -x -P SCRIPTDIR .github/ap/*.sh .github/ap/test/*.sh
actionlint -shellcheck=shellcheck .github/workflows/ap-sync.yml .github/workflows/ap-channel.yml
```

## 已知限制

- 推送凭据是仓库 secret `AP_SYNC_TOKEN`（只授权本仓库的 fine-grained PAT，Contents 和 Workflows 读写）。没有它时退回 GITHUB_TOKEN，而 GITHUB_TOKEN 没有 `workflows` 权限：上游提交里有 `.github/workflows` 改动时，推 Alpha 会被拒绝（退出码 12），要手动同步一次。
- 用 PAT 推送会触发上游自带的 workflow，所以每次同步先由 `guard` job 禁用所有不是 `ap-` 开头的 workflow。
- 上游把某个补丁合进 Alpha 后，alpha 通道会把它从 `ap/Alpha` 丢掉，stable 通道随之也不再带它，直到上游下一个正式标签包含它。
- alpha 每天可能发一个 prerelease，不会自动清理。
- amd64 产物不设 `GOAMD64`（Go 默认 v1），上游的 `amd64` 产物是 v3。
