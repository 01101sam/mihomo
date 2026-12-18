#!/usr/bin/env bash
# 同步并规划一个通道。用法：ap-sync.sh <alpha|stable>
#
# 在一个已配置 origin（fork）的 git 仓库里运行。做三件事：
#   1. 把通道的上游基点（alpha: 上游 Alpha 的最新提交；stable: 上游最新正式标签）算出来；
#   2. 把补丁（= 上游 Alpha..origin/ap/Alpha 的提交）rebase 到这个基点上；
#   3. 对比“基点 + 补丁 patch-id”和该通道最近一次 release 的 ap-release.json，
#      不同（或 AP_FORCE=true）才推送分支、分配 release tag，并输出构建计划。
# 判断只看当前状态，不看上一次运行做了什么，所以中途失败后重跑会收敛到同一结果。
#
# 推送用 actions/checkout 写入的凭据：AP_SYNC_TOKEN，没有时是 GITHUB_TOKEN，见 ap-sync.yml 开头。
#
# 环境变量：
#   GH_REPO           fork 的 owner/name，必填（gh-real.sh 缺它会拒绝加载，退出码 2）。
#                     本脚本会加 upstream 远端，不显式指定的话 gh 会把上游当成默认仓库
#   AP_FORCE          true 时无条件构建
#   AP_GH_LIB         GitHub API 适配层，默认同目录的 gh-real.sh（测试里换成 fake）
#   AP_UPSTREAM_URL   没有 upstream 远端时用它添加，默认 MetaCubeX/mihomo
#   AP_TODAY          release tag 里的日期 YYYYMMDD，默认今天（UTC）
#   AP_MAX_PATCHES    补丁提交数上限，默认 100；超过说明 ap/Alpha 的基点不对，拒绝 rebase
#   GITHUB_OUTPUT     存在时追加 build= 和 record=
# 标准输出：build=true|false 和 record=<ap-release.json 内容，仅 build=true 时非空>。
#
# 退出码：
#   0   成功（含“无需构建”）
#   2   用法或环境错误
#   10  补丁 rebase 冲突（已开或追加 issue，没有推送任何东西）
#   11  fork 的 Alpha 不是上游 Alpha 的祖先（上游改写了历史），不能 fast-forward
#   12  推送失败（被拒绝、租约过期）
#   13  origin 上还没有 ap/Alpha，需要先手动推一次补丁分支
set -euo pipefail

EX_USAGE=2
EX_CONFLICT=10
EX_DIVERGED=11
EX_PUSH=12
EX_BOOTSTRAP=13

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

log() { printf 'ap-sync: %s\n' "$*" >&2; }
die() {
  local code=$1
  shift
  printf 'ap-sync: error: %s\n' "$*" >&2
  exit "$code"
}

channel=${1:-}
case $channel in
  alpha | stable) ;;
  *) die "$EX_USAGE" "usage: ap-sync.sh <alpha|stable>" ;;
esac
force=false
[[ ${AP_FORCE:-} == true ]] && force=true
today=${AP_TODAY:-$(date -u +%Y%m%d)}
max_patches=${AP_MAX_PATCHES:-100}

# shellcheck source=gh-real.sh
source "${AP_GH_LIB:-$here/gh-real.sh}"

git rev-parse --git-dir >/dev/null 2>&1 || die "$EX_USAGE" "not inside a git repository"
git remote get-url origin >/dev/null 2>&1 || die "$EX_USAGE" "remote origin is missing"
git remote get-url upstream >/dev/null 2>&1 ||
  git remote add upstream "${AP_UPSTREAM_URL:-https://github.com/MetaCubeX/mihomo.git}"

# rebase 要写提交，runner 上没有 git 身份；签名配置在 rebase 命令里单独关掉
export GIT_COMMITTER_NAME=${GIT_COMMITTER_NAME:-github-actions[bot]}
export GIT_COMMITTER_EMAIL=${GIT_COMMITTER_EMAIL:-41898282+github-actions[bot]@users.noreply.github.com}

tmp=$(mktemp -d)
wt=$tmp/wt
cleanup() {
  git worktree remove --force "$wt" >/dev/null 2>&1 || true
  git worktree prune >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT

# 读上游时去掉 checkout 写入的凭据：上游是公开仓库，匿名即可，
# 不把只对 fork 有效的 GITHUB_TOKEN 发给另一个仓库（空值会清掉之前所有的 extraheader）
git_upstream() { git -c http.https://github.com/.extraheader= "$@"; }

# rev <ref>：打印 ref 指向的提交；不存在时无输出并返回 1
rev() { git rev-parse --verify --quiet "$1^{commit}"; }

# patch_ids_json <base> <tip>：base..tip 每个提交的 patch-id，按提交顺序，输出一行 JSON 数组。
# patch-id 只看 diff 内容，不看提交哈希和行号，所以补丁被 rebase 后不变。
patch_ids_json() {
  git -c diff.noprefix=false -c diff.mnemonicPrefix=false \
    log -p --reverse --no-merges --no-ext-diff --no-color "$1..$2" |
    git patch-id --stable |
    cut -d' ' -f1 |
    jq -Rnc '[inputs]'
}

latest_stable_tag() {
  local refs tag
  refs=$(git_upstream ls-remote --tags --refs upstream 'refs/tags/v*') || die "$EX_USAGE" "cannot list upstream tags"
  tag=$(sed -n 's#^[0-9a-f]*[[:space:]]refs/tags/\(v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$#\1#p' <<<"$refs" |
    LC_ALL=C sort -V | tail -n1)
  [[ -n $tag ]] || die "$EX_USAGE" "upstream has no stable tag (vX.Y.Z)"
  printf '%s' "$tag"
}

# ---------------------------------------------------------------- 取远端状态
# 先取 origin 再取 upstream：并行的另一个通道随时可能在推 ap/Alpha，
# 这个顺序保证上游一定不比我们看到的 ap/Alpha 的基点旧，补丁范围不会混进上游提交。
git fetch --no-tags --prune --quiet origin \
  '+refs/heads/Alpha:refs/remotes/origin/Alpha' '+refs/heads/ap/*:refs/remotes/origin/ap/*'
git_upstream fetch --no-tags --quiet upstream '+refs/heads/Alpha:refs/remotes/upstream/Alpha'

src_tip=$(rev refs/remotes/origin/ap/Alpha) ||
  die "$EX_BOOTSTRAP" "origin/ap/Alpha does not exist; push the patch branch there once by hand"
up_alpha=$(rev refs/remotes/upstream/Alpha) || die "$EX_USAGE" "upstream/Alpha is missing"

# ---------------------------------------------------------------- 通道的基点
origin_alpha=
if [[ $channel == alpha ]]; then
  branch=ap/Alpha
  upstream_ref=Alpha
  base=$up_alpha
  tag_prefix=alpha-ap.$today
  origin_alpha=$(rev refs/remotes/origin/Alpha) || origin_alpha=
  if [[ -n $origin_alpha ]] && ! git merge-base --is-ancestor "$origin_alpha" "$up_alpha"; then
    die "$EX_DIVERGED" "origin/Alpha (${origin_alpha:0:8}) is not an ancestor of upstream/Alpha (${up_alpha:0:8}); reset fork Alpha by hand"
  fi
else
  branch=ap/stable
  upstream_ref=$(latest_stable_tag)
  git_upstream fetch --no-tags --quiet upstream "+refs/tags/$upstream_ref:refs/ap/upstream-tag"
  base=$(rev refs/ap/upstream-tag)
  tag_prefix=$upstream_ref-ap.$today
fi
log "channel=$channel upstream=$upstream_ref@${base:0:8} patches=${up_alpha:0:8}..${src_tip:0:8}"

patch_count=$(git rev-list --count --no-merges "$up_alpha..$src_tip")
((patch_count <= max_patches)) ||
  die "$EX_USAGE" "$patch_count commits in upstream/Alpha..origin/ap/Alpha (limit $max_patches); is ap/Alpha based on upstream Alpha?"

# ---------------------------------------------------------------- rebase 补丁
# --onto 的“上游”取上游 Alpha：被 rebase 的恰好是 ap/Alpha 上、上游 Alpha 没有的提交。
# --reapply-cherry-picks：补丁若已被上游合进 Alpha 但还没进标签，stable 仍要带上它；
# 对 alpha 来说重放后变成空提交，会被 --empty=drop 丢掉。
# file_conflict_issue <body-file>：该通道已有 open 的 issue 就追加评论，没有才新开
file_conflict_issue() {
  local existing
  existing=$(ap_gh_issue_find "$channel" | sed -n 1p) || return 1
  if [[ -n $existing ]]; then
    ap_gh_issue_comment "$existing" "$1"
  else
    ap_gh_issue_open "$channel" "[ap-sync:$channel] 补丁与上游 $upstream_ref 冲突" "$1" >/dev/null
  fi
}

report_conflict() {
  local files conflict_commit body existing
  files=$(git -C "$wt" diff --name-only --diff-filter=U)
  conflict_commit=$(git -C "$wt" log -1 --format='%h %s' REBASE_HEAD 2>/dev/null || echo unknown)
  git -C "$wt" rebase --abort >/dev/null 2>&1 || true
  body=$tmp/issue.md
  {
    echo "通道 \`$channel\` 在 rebase 补丁到上游 \`$upstream_ref\`（\`$base\`）时冲突，本次没有推送任何分支，也没有发布。"
    echo
    echo "- 冲突的补丁提交：\`$conflict_commit\`"
    echo "- 冲突文件："
    # shellcheck disable=SC2016
    sed 's/^/  - `/; s/$/`/' <<<"$files"
    echo "- 补丁（\`origin/ap/Alpha\` 上、上游 Alpha 没有的提交）："
    # shellcheck disable=SC2016
    git log --reverse --no-merges --format='  - `%h` %s' "$up_alpha..$src_tip"
    if [[ -n ${GITHUB_RUN_ID:-} ]]; then
      echo "- 运行记录：${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}/actions/runs/$GITHUB_RUN_ID"
    fi
    echo
    if [[ $channel == alpha ]]; then
      echo "处理：在本地把 \`ap/Alpha\` rebase 到 \`upstream/Alpha\`，解决冲突后 force push。下一次同步成功时本 issue 会自动关闭。"
    else
      echo "处理：补丁需要同时能应用到上游 Alpha 和 \`$upstream_ref\`。调整 \`ap/Alpha\` 上的补丁后 force push，或者等上游发下一个正式标签。下一次同步成功时本 issue 会自动关闭。"
    fi
  } >"$body"
  # 开不了 issue（比如 fork 默认关闭了 Issues）不能盖掉冲突这个主信号，退出码照旧
  file_conflict_issue "$body" ||
    log "warning: could not open or update the conflict issue; are Issues enabled on this repository?"
  die "$EX_CONFLICT" "rebase conflict on channel $channel in $conflict_commit"
}

git worktree add --quiet --detach "$wt" "$src_tip"
if git -C "$wt" -c commit.gpgsign=false rebase --quiet --onto "$base" "$up_alpha" \
  --reapply-cherry-picks --empty=drop >/dev/null 2>&1; then
  fresh_tip=$(git -C "$wt" rev-parse HEAD)
else
  report_conflict
fi
ids=$(patch_ids_json "$base" "$fresh_tip")

# 目标分支上已经是“基点 + 同样补丁”时沿用它：rebase 每次都会产生新哈希，
# 不沿用的话，构建失败后的每次重试都会 force push 一个内容相同的新提交。
cur_sha=$(rev "refs/remotes/origin/$branch") || cur_sha=
tip=$fresh_tip
if [[ -n $cur_sha ]] && git merge-base --is-ancestor "$base" "$cur_sha" &&
  [[ $(patch_ids_json "$base" "$cur_sha") == "$ids" ]]; then
  tip=$cur_sha
fi

# ---------------------------------------------------------------- 要不要构建
prev=$(ap_gh_last_record "$channel")
if [[ $force == true ]]; then
  build=true
  reason="force"
elif [[ -z $prev ]]; then
  build=true
  reason="no previous release"
else
  prev_sha=$(jq -r '.upstreamSha' <<<"$prev")
  prev_ids=$(jq -c '.patchIds' <<<"$prev")
  if [[ $prev_sha != "$base" ]]; then
    build=true
    reason="upstream moved ${prev_sha:0:8} -> ${base:0:8}"
  elif [[ $prev_ids != "$ids" ]]; then
    build=true
    reason="patch set changed $prev_ids -> $ids"
  else
    build=false
    reason="up to date"
  fi
fi
log "build=$build ($reason)"

# ---------------------------------------------------------------- 推送
# 一次 --atomic 推完：Alpha 镜像和补丁分支要么一起前进，要么都不动。
# 补丁分支用 --force-with-lease 钉住刚取到的值，同步期间你推了新补丁就会被拒绝而不是被覆盖。
push_args=(--atomic)
push_specs=()
if [[ $channel == alpha && $origin_alpha != "$up_alpha" ]]; then
  push_specs+=("$up_alpha:refs/heads/Alpha")
fi
if [[ $build == true && $tip != "$cur_sha" ]]; then
  push_args+=("--force-with-lease=refs/heads/$branch:$cur_sha")
  push_specs+=("$tip:refs/heads/$branch")
fi
if ((${#push_specs[@]} > 0)); then
  log "push ${push_specs[*]}"
  git push --quiet "${push_args[@]}" origin "${push_specs[@]}" ||
    die "$EX_PUSH" "push failed. without the AP_SYNC_TOKEN secret, GITHUB_TOKEN cannot push commits that touch .github/workflows (needs the 'workflows' permission); a stale lease also lands here"
fi

# ---------------------------------------------------------------- release tag 与输出
record=
if [[ $build == true ]]; then
  # 同一天已有 <prefix>.1 .. <prefix>.K 时分配 K+1（草稿也占名字）
  n=$(ap_gh_release_tags | awk -v p="$tag_prefix." \
    'index($0, p) == 1 { s = substr($0, length(p) + 1); if (s ~ /^[0-9]+$/ && s + 0 > m) m = s + 0 } END { print m + 1 }')
  version=$tag_prefix.$n
  record=$(jq -nc --arg channel "$channel" --arg version "$version" --arg ref "$upstream_ref" \
    --arg sha "$base" --argjson ids "$ids" --arg built "$tip" \
    '{channel: $channel, version: $version, upstreamRef: $ref, upstreamSha: $sha, patchIds: $ids, builtSha: $built}')
fi
printf 'build=%s\nrecord=%s\n' "$build" "$record"
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
  printf 'build=%s\nrecord=%s\n' "$build" "$record" >>"$GITHUB_OUTPUT"
fi

# 走到这里说明同步成功：关掉这个通道遗留的冲突 issue。关不掉只警告，不让成功的同步变红
close_conflict_issues() {
  local issue
  for issue in $(ap_gh_issue_find "$channel"); do
    ap_gh_issue_close "$issue" "同步已恢复：通道 \`$channel\` 已基于 \`$upstream_ref\`（\`${base:0:8}\`）成功 rebase，自动关闭。"
  done
}
close_conflict_issues || log "warning: could not close the conflict issues"
