#!/usr/bin/env bash
# ap-sync.sh / gh-real.sh / release.sh 的本地测试。不碰网络、不碰真实 GitHub：
#   A. 临时目录里搭假 upstream、假 fork（bare 仓库），GitHub API 用 fake-gh.sh 替换；
#   B. 用假的 gh 命令检查 gh-real.sh 的解析和命令行；
#   C. 用假的 gh 命令检查 release.sh 的发布顺序。
# 用法：.github/ap/test/run.sh        全部通过退出 0，否则退出 1。
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ap=$(dirname "$here")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 隔离用户的 git 配置（本机全局配置里有签名程序）
export GIT_CONFIG_GLOBAL=$tmp/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global user.name tester
git config --global user.email tester@example.com
git config --global init.defaultBranch Alpha
git config --global advice.detachedHead false
# 万一哪个用例忘了配 upstream，也不会去连真实的 GitHub
export AP_UPSTREAM_URL=/nonexistent/upstream.git

pass=0
fail=0
check() { # check <描述> <期望> <实际>
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
    printf 'ok   %s\n' "$1"
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n       expected: %s\n       actual:   %s\n' "$1" "$2" "$3"
  fi
}
check_contains() { # check_contains <描述> <子串> <文本>
  if [[ $3 == *"$2"* ]]; then
    pass=$((pass + 1))
    printf 'ok   %s\n' "$1"
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n       missing:  %s\n       in:       %s\n' "$1" "$2" "$3"
  fi
}

# ============================================================ A. 同步与决策
w=
tick=0
commit_seed() { git -C "$w/seed" add -A && git -C "$w/seed" commit -q -m "$1"; }
seed_push() { git -C "$w/seed" push -q origin Alpha; }
make_world() { # make_world <名字>：upstream 有 Alpha 和一组标签，fork 是它的副本
  w=$tmp/$1
  mkdir -p "$w/fake"
  git init -q --bare "$w/upstream.git"
  git clone -q "$w/upstream.git" "$w/seed" 2>/dev/null
  seq -f 'line %02g' 1 20 >"$w/seed/core.txt"
  seq -f 'other %g' 1 3 >"$w/seed/other.txt"
  commit_seed 'U1 initial'
  git -C "$w/seed" tag v1.9.0
  echo 'other 2' >>"$w/seed/other.txt"
  commit_seed 'U2 other'
  git -C "$w/seed" tag -a v1.10.0 -m v1.10.0
  echo 'other 3' >>"$w/seed/other.txt"
  commit_seed 'U3 other'
  # 不是正式标签的不能被选中
  git -C "$w/seed" tag v1.11.0-rc.1
  git -C "$w/seed" tag v2.0.0-beta
  git -C "$w/seed" tag Prerelease-Alpha
  git -C "$w/seed" push -q origin Alpha --tags
  git clone -q --bare "$w/upstream.git" "$w/fork.git"
  git clone -q "$w/fork.git" "$w/work" 2>/dev/null
  git -C "$w/work" remote add upstream "$w/upstream.git"
}
add_patches() { # 在 fork 上建 ap/Alpha = Alpha + 两个补丁
  git -C "$w/work" checkout -q -b ap/Alpha origin/Alpha
  sed -i '5s/.*/line 05 patched/' "$w/work/core.txt"
  git -C "$w/work" commit -q -am 'fix: patch one'
  echo adapter >"$w/work/adapter.txt"
  git -C "$w/work" add adapter.txt
  git -C "$w/work" commit -q -m 'feat: patch two'
  git -C "$w/work" push -q origin ap/Alpha
}

fork() { git --git-dir="$w/fork.git" "$@"; }
snap() { fork for-each-ref --format='%(refname) %(objectname)' refs/heads; }
fork_sha() { fork rev-parse "$1^{commit}"; }
up_sha() { git --git-dir="$w/upstream.git" rev-parse "$1^{commit}"; }
is_ancestor() { fork merge-base --is-ancestor "$1" "$2" && echo true || echo false; }

rc=0
stdout=
stderr=
out_build=
out_record=
run_sync() { # run_sync <通道> [VAR=值 ...]：结果放在 rc / stdout / stderr / out_build / out_record
  local ch=$1
  shift
  tick=$((tick + 1))
  rc=0
  # 每次运行的提交时间不同，rebase 产生的提交哈希才会不同，“沿用已有分支”的断言才有意义
  (cd "$w/work" && env AP_GH_LIB="$here/fake-gh.sh" AP_FAKE_DIR="$w/fake" AP_TODAY=20261218 \
    GIT_COMMITTER_DATE="$((1800000000 + tick)) +0000" "$@" "$ap/ap-sync.sh" "$ch") >"$tmp/stdout" 2>"$tmp/stderr" || rc=$?
  stdout=$(<"$tmp/stdout")
  stderr=$(<"$tmp/stderr")
  out_build=$(sed -n 's/^build=//p' "$tmp/stdout")
  out_record=$(sed -n 's/^record=//p' "$tmp/stdout")
}
rec() { jq -r "$@" <<<"$out_record"; }
fake_publish() { # 模拟 release.sh 发布成功：记下 record 和 tag
  printf '%s' "$out_record" >"$w/fake/record-$(rec .channel).json"
  rec .version >>"$w/fake/tags.txt"
}
issue_count() { find "$w/fake/issue" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' '; }

echo '== A1 引导：origin 上没有 ap/Alpha'
make_world a
before=$(snap)
run_sync alpha
check 'missing ap/Alpha exits 13' 13 "$rc"
check 'missing ap/Alpha pushes nothing' "$before" "$(snap)"
add_patches

echo '== A2 首次运行：没有历史 release，构建 alpha'
before=$(snap)
gh_out=$tmp/github_output
run_sync alpha GITHUB_OUTPUT="$gh_out"
check 'first alpha run exits 0' 0 "$rc"
check 'first alpha run builds' true "$out_build"
check 'tag is alpha-ap.<date>.1' alpha-ap.20261218.1 "$(rec .version)"
check 'upstreamRef is Alpha' Alpha "$(rec .upstreamRef)"
check 'upstreamSha is upstream Alpha' "$(up_sha Alpha)" "$(rec .upstreamSha)"
check 'builtSha is the existing ap/Alpha tip' "$(fork_sha ap/Alpha)" "$(rec .builtSha)"
check 'patchIds has two entries' 2 "$(rec '.patchIds | length')"
check 'nothing pushed (already based on upstream)' "$before" "$(snap)"
check 'GITHUB_OUTPUT carries the same lines as stdout' "$stdout" "$(<"$gh_out")"
ids_first=$(rec -c .patchIds)
fake_publish

echo '== A3 已经最新：什么都不做'
before=$(snap)
run_sync alpha
check 'up-to-date exits 0' 0 "$rc"
check 'up-to-date does not build' false "$out_build"
check 'up-to-date has an empty record' '' "$out_record"
check 'up-to-date pushes nothing' "$before" "$(snap)"

echo '== A4 上游 Alpha 有新提交：rebase 并构建 alpha'
echo 'other 4' >>"$w/seed/other.txt"
commit_seed 'U4 other'
seed_push
old_ap=$(fork_sha ap/Alpha)
run_sync alpha
check 'new upstream commit exits 0' 0 "$rc"
check 'new upstream commit builds' true "$out_build"
check 'fork Alpha follows upstream Alpha' "$(up_sha Alpha)" "$(fork_sha Alpha)"
check 'ap/Alpha was rebased onto the new Alpha' "$(fork_sha Alpha)" "$(fork rev-parse ap/Alpha~2)"
check 'ap/Alpha was force-updated' false "$(is_ancestor "$old_ap" ap/Alpha)"
check 'builtSha is the new ap/Alpha tip' "$(fork_sha ap/Alpha)" "$(rec .builtSha)"
check 'upstreamSha moved' "$(up_sha Alpha)" "$(rec .upstreamSha)"
check 'patch-ids survive the rebase' "$ids_first" "$(rec -c .patchIds)"
check 'patch is still applied at the tip' 'line 05 patched' "$(fork show ap/Alpha:core.txt | sed -n 5p)"
check 'second build of the day gets N+1' alpha-ap.20261218.2 "$(rec .version)"
fake_publish

echo '== A5 force：无条件构建，N 继续加 1，已经正确的分支不重推'
before=$(snap)
run_sync alpha AP_FORCE=true
check 'force exits 0' 0 "$rc"
check 'force builds although up to date' true "$out_build"
check 'force gets N+1 again' alpha-ap.20261218.3 "$(rec .version)"
check 'force keeps the existing tip as builtSha' "$(fork_sha ap/Alpha)" "$(rec .builtSha)"
check 'force pushes nothing' "$before" "$(snap)"
run_sync alpha AP_FORCE=false
check 'AP_FORCE=false does not force' false "$out_build"

echo '== A6 stable：选最新正式标签并把补丁 rebase 上去'
before_alpha=$(fork_sha ap/Alpha)
run_sync stable
check 'stable first run exits 0' 0 "$rc"
check 'stable builds' true "$out_build"
check 'stable picks v1.10.0 (version sort, no rc/beta, annotated tag peeled)' v1.10.0 "$(rec .upstreamRef)"
check 'stable upstreamSha is the tag commit' "$(up_sha v1.10.0)" "$(rec .upstreamSha)"
check 'stable tag is <tag>-ap.<date>.1' v1.10.0-ap.20261218.1 "$(rec .version)"
check 'ap/stable was created at builtSha' "$(fork_sha ap/stable)" "$(rec .builtSha)"
check 'ap/stable is the tag plus two patches' 2 "$(fork rev-list --count v1.10.0..ap/stable)"
check 'ap/stable is based on the tag' "$(up_sha v1.10.0)" "$(fork rev-parse ap/stable~2)"
check 'stable patch-ids equal the alpha ones' "$ids_first" "$(rec -c .patchIds)"
check 'stable run leaves ap/Alpha alone' "$before_alpha" "$(fork_sha ap/Alpha)"
fake_publish

echo '== A7 stable 已经最新 / force'
before=$(snap)
run_sync stable
check 'stable up to date does not build' false "$out_build"
check 'stable up to date pushes nothing' "$before" "$(snap)"
run_sync stable AP_FORCE=true
check 'stable force builds' true "$out_build"
check 'stable force N+1' v1.10.0-ap.20261218.2 "$(rec .version)"
check 'stable force reuses ap/stable (no repush)' "$before" "$(snap)"

echo '== A8 上游发新正式标签：stable 重新构建，ap/stable 被 force 更新'
echo 'other 5' >>"$w/seed/other.txt"
commit_seed 'U5 other'
seed_push
git -C "$w/seed" tag v1.10.1
git -C "$w/seed" push -q origin v1.10.1
old_stable=$(fork_sha ap/stable)
run_sync stable
check 'new stable tag exits 0' 0 "$rc"
check 'new stable tag builds' true "$out_build"
check 'stable follows the new tag' v1.10.1 "$(rec .upstreamRef)"
check 'N restarts for a new tag prefix' v1.10.1-ap.20261218.1 "$(rec .version)"
check 'ap/stable was force-updated' false "$(is_ancestor "$old_stable" ap/stable)"
check 'ap/stable is based on the new tag' "$(up_sha v1.10.1)" "$(fork rev-parse ap/stable~2)"
fake_publish
run_sync alpha
check 'alpha follows the same upstream commit' true "$out_build"
fake_publish

echo '== A9 补丁冲突：区分的退出码、不推送、开 issue、不重复开'
sed -i '5s/.*/line 05 upstream/' "$w/seed/core.txt"
commit_seed 'U6 touches the patched line'
seed_push
before=$(snap)
run_sync alpha
check 'conflict exits 10' 10 "$rc"
check 'conflict pushes nothing (Alpha stays behind too)' "$before" "$(snap)"
check 'conflict opens exactly one issue' 1 "$(issue_count)"
check 'issue is for channel alpha' alpha "$(<"$w/fake/issue/1/channel")"
check_contains 'issue title carries the channel marker' '[ap-sync:alpha]' "$(<"$w/fake/issue/1/title")"
check_contains 'issue names the conflict file' core.txt "$(<"$w/fake/issue/1/body")"
check_contains 'issue names the conflicting patch' 'fix: patch one' "$(<"$w/fake/issue/1/body")"
check_contains 'issue names the upstream commit' "$(up_sha Alpha)" "$(<"$w/fake/issue/1/body")"
check 'conflict leaves the work clone clean' '' "$(git -C "$w/work" status --porcelain)"
check 'conflict leaves no temporary worktree behind' 1 "$(git -C "$w/work" worktree list | wc -l | tr -d ' ')"
run_sync alpha
check 'second conflict run exits 10 again' 10 "$rc"
check 'second conflict run does not open another issue' 1 "$(issue_count)"
check_contains 'second conflict run comments on the open issue' core.txt "$(<"$w/fake/issue/1/comments")"
run_sync stable
check 'stable is independent of the alpha conflict' 0 "$rc"
check 'alpha issue stays open after a stable success' open "$(<"$w/fake/issue/1/state")"

echo '== A10 手动解决冲突后，下一次同步成功并关闭 issue'
git -C "$w/work" checkout -q ap/Alpha
git -C "$w/work" fetch -q upstream
git -C "$w/work" rebase upstream/Alpha >/dev/null 2>&1 || true
sed -i '/^<<<<<<<\|^=======\|^>>>>>>>/d' "$w/work/core.txt"
sed -i '5,6c line 05 patched' "$w/work/core.txt"
git -C "$w/work" add core.txt
GIT_EDITOR=true git -C "$w/work" rebase --continue >/dev/null 2>&1
git -C "$w/work" push -q -f origin ap/Alpha
run_sync alpha
check 'after resolving, alpha succeeds' 0 "$rc"
check 'after resolving, alpha builds the new base' true "$out_build"
check 'fork Alpha caught up with upstream' "$(up_sha Alpha)" "$(fork_sha Alpha)"
check 'the manually pushed ap/Alpha is kept as is' "$(fork_sha ap/Alpha)" "$(rec .builtSha)"
check 'the conflict issue is closed' closed "$(<"$w/fake/issue/1/state")"
check_contains 'the closing comment names the channel' alpha "$(<"$w/fake/issue/1/close-comment")"
fake_publish

echo '== A11 stable 冲突：另一个通道的 issue，退出码相同'
git -C "$w/seed" checkout -q -b prep v1.10.1
sed -i '5s/.*/line 05 from a tag/' "$w/seed/core.txt"
git -C "$w/seed" commit -q -am 'T1 tag commit that conflicts'
git -C "$w/seed" tag v1.10.2
git -C "$w/seed" push -q origin v1.10.2
git -C "$w/seed" checkout -q Alpha
before=$(snap)
run_sync stable
check 'stable conflict exits 10' 10 "$rc"
check 'stable conflict pushes nothing' "$before" "$(snap)"
check 'stable conflict opens its own issue' 2 "$(issue_count)"
check 'stable issue is for channel stable' stable "$(<"$w/fake/issue/2/channel")"

echo '== A12 上游改写了 Alpha：不能 fast-forward，退出码 11'
git -C "$w/seed" checkout -q -B Alpha v1.9.0
echo rewritten >"$w/seed/rewritten.txt"
commit_seed 'rewritten history'
git -C "$w/seed" push -q -f origin Alpha
before=$(snap)
run_sync alpha
check 'diverged Alpha exits 11' 11 "$rc"
check 'diverged Alpha pushes nothing' "$before" "$(snap)"

echo '== A13 补丁已被上游合入 Alpha（还没进标签）：alpha 丢掉它，stable 保留它'
make_world b
git -C "$w/work" remote remove upstream # 让脚本自己添加 upstream 远端
add_patches
git -C "$w/seed" fetch -q "$w/fork.git" ap/Alpha
# 内容相同但提交不同（提交信息不同）：patch-id 相同，rebase 的 cherry-pick 检测会认为它已经在上游
git -C "$w/seed" cherry-pick --no-commit "$(fork_sha ap/Alpha~1)" >/dev/null
commit_seed 'upstream adopts the fix'
seed_push
# stable 先跑：补丁在 ap/Alpha 上还在，--reapply-cherry-picks 让它不被“上游 Alpha 已有”误判成已应用
run_sync stable AP_UPSTREAM_URL="$w/upstream.git"
check 'adopted patch: stable keeps both patches (the tag lacks the change)' 2 "$(rec '.patchIds | length')"
check 'adopted patch: stable tip has the change' 'line 05 patched' "$(fork show ap/stable:core.txt | sed -n 5p)"
run_sync alpha AP_UPSTREAM_URL="$w/upstream.git"
check 'adopted patch: alpha exits 0' 0 "$rc"
check 'adopted patch: the script added the upstream remote itself' "$w/upstream.git" "$(git -C "$w/work" remote get-url upstream)"
check 'adopted patch: alpha drops it, only patch two remains' 1 "$(rec '.patchIds | length')"
check 'adopted patch: alpha tip has the change from upstream' 'line 05 patched' "$(fork show ap/Alpha:core.txt | sed -n 5p)"

echo '== A14 同步期间有人推了新补丁：租约失败，不覆盖对方的推送'
echo 'other 8' >>"$w/seed/other.txt"
commit_seed 'U-next0 other'
seed_push
before_alpha=$(fork_sha Alpha)
# 在“取完远端、推送之前”的窗口里，给 fork 的 ap/Alpha 追加一个提交，模拟你在同步期间推了新补丁
# shellcheck disable=SC2016 # 单引号是故意的：钩子文本在 fake-gh.sh 里 eval 时才展开
hook='c=$(git --git-dir="$FORK" commit-tree -p ap/Alpha -m concurrent "ap/Alpha^{tree}") && git --git-dir="$FORK" update-ref refs/heads/ap/Alpha "$c"'
run_sync alpha AP_UPSTREAM_URL="$w/upstream.git" FORK="$w/fork.git" AP_FAKE_HOOK="$hook"
check 'stale lease exits 12' 12 "$rc"
check 'the concurrent push to ap/Alpha survives' concurrent "$(fork log -1 --format=%s ap/Alpha)"
check 'the lease failure leaves Alpha alone too (atomic)' "$before_alpha" "$(fork_sha Alpha)"

echo '== A15 推送被拒：退出码 12，提示 workflows 权限，没有部分推送'
printf '#!/bin/sh\necho "remote: refusing to allow a GitHub App to create or update workflow" >&2\nexit 1\n' >"$w/fork.git/hooks/pre-receive"
chmod +x "$w/fork.git/hooks/pre-receive"
echo 'other 9' >>"$w/seed/other.txt"
commit_seed 'U-next other'
seed_push
before=$(snap)
run_sync alpha AP_UPSTREAM_URL="$w/upstream.git"
check 'rejected push exits 12' 12 "$rc"
check_contains 'rejected push explains the workflows permission' workflows "$stderr"
check 'rejected push leaves the fork untouched (atomic)' "$before" "$(snap)"

echo '== A16 fork 关闭了 Issues：冲突仍以退出码 10 失败，成功的同步仍是 0'
make_world c
add_patches
run_sync alpha AP_FAKE_ISSUES_DISABLED=1
check 'issues disabled: a normal sync still succeeds' 0 "$rc"
check 'issues disabled: the build plan is still produced' true "$out_build"
fake_publish
sed -i '5s/.*/line 05 upstream/' "$w/seed/core.txt"
commit_seed 'U4 touches the patched line'
seed_push
run_sync alpha AP_FAKE_ISSUES_DISABLED=1 AP_UPSTREAM_URL="$w/upstream.git"
check 'issues disabled: conflict still exits 10' 10 "$rc"
check_contains 'issues disabled: the failure to report is only a warning' 'warning: could not open or update the conflict issue' "$stderr"

echo '== A17 没有补丁（都被上游合入）也能构建；补丁数超限时拒绝'
make_world d
git -C "$w/work" push -q origin origin/Alpha:refs/heads/ap/Alpha
run_sync alpha
check 'no patches: alpha succeeds' 0 "$rc"
check 'no patches: patchIds is empty' '[]' "$(rec -c .patchIds)"
check 'no patches: alpha builds the upstream tip itself' "$(up_sha Alpha)" "$(rec .builtSha)"
run_sync stable
check 'no patches: stable succeeds' 0 "$rc"
check 'no patches: stable builds the tag commit itself' "$(up_sha v1.10.0)" "$(rec .builtSha)"
add_patches
git -C "$w/work" push -q -f origin ap/Alpha
before=$(snap)
run_sync alpha AP_MAX_PATCHES=1
check 'too many patches: exits 2' 2 "$rc"
check_contains 'too many patches: says why' 'limit 1' "$stderr"
check 'too many patches: pushes nothing' "$before" "$(snap)"

# ============================================================ B. gh-real.sh 对 gh 命令的使用
echo '== B gh-real.sh（假 gh 命令）'
stub=$tmp/stub
mkdir -p "$stub/bin"
cat >"$stub/bin/gh" <<'STUB'
#!/usr/bin/env bash
# 假 gh：记录调用，按子命令返回 $STUB_DIR 下的预置数据；支持 --jq
echo "gh $*" >>"$STUB_DIR/calls.log"
args=("$@")
jqexpr=
for ((i = 0; i < ${#args[@]}; i++)); do
  [[ ${args[i]} == --jq ]] && jqexpr=${args[i + 1]}
done
emit() { if [[ -n $jqexpr ]]; then jq -r "$jqexpr" <"$1"; else cat "$1"; fi; }
case "$1 $2" in
  "release list") emit "$STUB_DIR/releases.json" ;;
  "release download") cat "$STUB_DIR/asset-$3.json" ;;
  "issue list") emit "$STUB_DIR/issues.json" ;;
  "issue create") echo "https://github.com/o/r/issues/42" ;;
  *) ;;
esac
STUB
chmod +x "$stub/bin/gh"
export STUB_DIR=$stub
cat >"$stub/releases.json" <<'JSON'
[
  {"tagName":"alpha-ap.20261218.9","isDraft":true,"createdAt":"2026-12-18T09:00:00Z"},
  {"tagName":"v1.10.1-ap.20261218.1","isDraft":false,"createdAt":"2026-12-18T08:00:00Z"},
  {"tagName":"alpha-ap.20261218.2","isDraft":false,"createdAt":"2026-12-18T07:00:00Z"},
  {"tagName":"alpha-ap.20261217.1","isDraft":false,"createdAt":"2026-12-17T07:00:00Z"},
  {"tagName":"v1.10.1","isDraft":false,"createdAt":"2026-12-18T10:00:00Z"}
]
JSON
echo '{"version":"alpha-ap.20261218.2"}' >"$stub/asset-alpha-ap.20261218.2.json"
echo '{"version":"v1.10.1-ap.20261218.1"}' >"$stub/asset-v1.10.1-ap.20261218.1.json"
cat >"$stub/issues.json" <<'JSON'
[
  {"number":7,"title":"[ap-sync:stable] 补丁与上游 v1.10.1 冲突"},
  {"number":5,"title":"[ap-sync:alpha] 补丁与上游 Alpha 冲突"},
  {"number":3,"title":"[ap-sync:alpha] 另一个同类 issue"},
  {"number":2,"title":"unrelated issue"}
]
JSON
# shellcheck source=../gh-real.sh
source "$ap/gh-real.sh"
old_path=$PATH
export PATH=$stub/bin:$PATH
check 'last_record(alpha) skips drafts, other channel and upstream-style tags' \
  '{"version":"alpha-ap.20261218.2"}' "$(ap_gh_last_record alpha)"
check 'last_record(stable) finds the stable release' \
  '{"version":"v1.10.1-ap.20261218.1"}' "$(ap_gh_last_record stable)"
check 'release_tags lists every tag including drafts' 5 "$(ap_gh_release_tags | wc -l | tr -d ' ')"
check 'issue_find only returns open issues of the channel' $'5\n3' "$(ap_gh_issue_find alpha)"
check 'issue_find(stable)' 7 "$(ap_gh_issue_find stable)"
: >"$STUB_DIR/calls.log"
echo body >"$tmp/body.md"
check 'issue_open returns the new issue number' 42 "$(ap_gh_issue_open alpha 'title x' "$tmp/body.md")"
check_contains 'issue_open creates the label first (idempotent)' 'gh label create ap-sync' "$(sed -n 1p "$STUB_DIR/calls.log")"
check_contains 'issue_open labels the issue' '--label ap-sync' "$(sed -n 2p "$STUB_DIR/calls.log")"
PATH=$old_path

# ============================================================ C. release.sh
echo '== C release.sh（假 gh 命令）'
mkdist() {
  local d=$1 f
  mkdir -p "$d"
  for f in mihomo-linux-amd64.gz mihomo-linux-arm64.gz mihomo-darwin-amd64.gz mihomo-darwin-arm64.gz mihomo-windows-amd64.exe.gz; do
    echo "binary of $f" >"$d/$f"
  done
}
calls=
run_release() { # run_release <通道> <dist> <releases.json 内容>
  local record
  record=$(jq -nc --arg c "$1" '{channel: $c, version: ($c + "-ver"), upstreamRef: "r", upstreamSha: "u", patchIds: ["p1"], builtSha: "b0b0", extra: "dropped"}')
  printf '%s' "$3" >"$stub/releases.json"
  : >"$stub/calls.log"
  rc=0
  PATH=$stub/bin:$PATH AP_RECORD=$record "$ap/release.sh" "$2" >"$tmp/rel.out" 2>&1 || rc=$?
  calls=$(<"$stub/calls.log")
}
mkdist "$tmp/dist1"
run_release alpha "$tmp/dist1" '[]'
check 'release alpha exits 0' 0 "$rc"
check_contains 'alpha release is created as a draft targeting builtSha' \
  'gh release create alpha-ver --draft --target b0b0 --title alpha-ver --notes-file' "$calls"
check_contains 'alpha create passes --prerelease' '--prerelease' "$(grep 'release create' <<<"$calls")"
check_contains 'alpha create uploads the sums and the record last' "$tmp/dist1/SHA256SUMS $tmp/dist1/ap-release.json" "$calls"
check 'alpha is published last, not latest, still prerelease' \
  'gh release edit alpha-ver --draft=false --prerelease=true --latest=false' "$(tail -n1 <<<"$calls")"
check 'ap-release.json keeps exactly the schema fields' \
  '["builtSha","channel","patchIds","upstreamRef","upstreamSha","version"]' "$(jq -c 'keys' "$tmp/dist1/ap-release.json")"
check 'SHA256SUMS verifies all five assets' 5 "$(cd "$tmp/dist1" && sha256sum -c SHA256SUMS 2>&1 | grep -c ': OK')"
mkdist "$tmp/dist2"
run_release stable "$tmp/dist2" '[]'
check 'stable create has no --prerelease' '' "$(grep 'release create' <<<"$calls" | grep -o -e '--prerelease' || true)"
check 'stable is published as latest' \
  'gh release edit stable-ver --draft=false --prerelease=false --latest=true' "$(tail -n1 <<<"$calls")"
mkdist "$tmp/dist3"
run_release alpha "$tmp/dist3" '[{"tagName":"alpha-ver","isDraft":false}]'
check 'already published: exits 0' 0 "$rc"
check 'already published: creates nothing' '' "$(grep -E 'release (create|edit|delete)' <<<"$calls" || true)"
mkdist "$tmp/dist4"
run_release alpha "$tmp/dist4" '[{"tagName":"alpha-ver","isDraft":true}]'
check 'stale draft is deleted before the retry' 'gh release delete alpha-ver --yes' "$(grep 'release delete' <<<"$calls")"
check 'stale draft: release is recreated and published' 2 "$(grep -cE 'release (create|edit)' <<<"$calls")"
mkdist "$tmp/dist5"
rm "$tmp/dist5/mihomo-darwin-arm64.gz"
run_release alpha "$tmp/dist5" '[]'
check 'missing asset fails' 1 "$rc"
check 'missing asset publishes nothing' '' "$(grep -E 'release (create|edit|delete)' <<<"$calls" || true)"

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
