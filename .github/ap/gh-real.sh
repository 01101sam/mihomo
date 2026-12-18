#!/usr/bin/env bash
# GitHub API 适配层（真实实现，基于 gh CLI）。
#
# ap-sync.sh 只通过下面这几个函数接触 GitHub，测试里用 test/fake-gh.sh 整体替换。
# 本文件只能被 source，不能直接执行。需要环境变量 GH_TOKEN，不在仓库目录时还需要 GH_REPO。
#
#   ap_gh_last_record <channel>        打印该通道最近一次已发布 release 的 ap-release.json；没有则无输出
#   ap_gh_release_tags                 每行打印一个已有 release 的 tag（含草稿）
#   ap_gh_issue_find <channel>         每行打印一个该通道仍 open 的 ap-sync issue 编号
#   ap_gh_issue_open <channel> <title> <body-file>   新开 issue，打印编号
#   ap_gh_issue_comment <number> <body-file>
#   ap_gh_issue_close <number> <comment>

# 通道对应的 release tag 形状：alpha-ap.<日期>.<N> 与 v<X.Y.Z>-ap.<日期>.<N>
ap_gh_tag_regex() {
  case "$1" in
    alpha) printf '%s' '^alpha-ap\.[0-9]{8}\.[0-9]+$' ;;
    stable) printf '%s' '^v[0-9]+\.[0-9]+\.[0-9]+-ap\.[0-9]{8}\.[0-9]+$' ;;
    *) echo "unknown channel: $1" >&2; return 2 ;;
  esac
}

ap_gh_last_record() {
  local re tag
  re=$(ap_gh_tag_regex "$1")
  # 草稿不算：release.sh 先建草稿、传完全部资产后才发布，所以已发布的 release 一定带完整的 ap-release.json
  tag=$(gh release list --limit 1000 --json tagName,isDraft,createdAt |
    jq -r --arg re "$re" '[.[] | select((.isDraft | not) and (.tagName | test($re)))] | sort_by(.createdAt) | reverse | (.[0].tagName // empty)')
  [[ -n $tag ]] || return 0
  # 最近的 release 缺 ap-release.json 时让它报错中断：静默当作“没有记录”会每天重复构建发布
  gh release download "$tag" --pattern ap-release.json --output -
}

ap_gh_release_tags() {
  gh release list --limit 1000 --json tagName --jq '.[].tagName'
}

ap_gh_issue_find() {
  gh issue list --label ap-sync --state open --limit 100 --json number,title |
    jq -r --arg p "[ap-sync:$1]" '.[] | select(.title | startswith($p)) | .number'
}

ap_gh_issue_open() {
  # 标签不存在时 gh issue create 会直接失败，先幂等地建好
  gh label create ap-sync --color D93F0B --description "ap-sync workflow reports" --force >/dev/null
  gh issue create --title "$2" --body-file "$3" --label ap-sync |
    sed -n 's#.*/issues/\([0-9][0-9]*\)$#\1#p'
}

ap_gh_issue_comment() {
  gh issue comment "$1" --body-file "$2" >/dev/null
}

ap_gh_issue_close() {
  gh issue close "$1" --comment "$2" >/dev/null
}
