#!/usr/bin/env bash
# gh CLI 的测试替身：当作 PATH 里的 `gh` 命令用，状态存在 $STUB_DIR/repos/<owner>__<name>/ 下。
#
# 目标仓库的解析和真的 gh 一致：-R/--repo > GH_REPO 环境变量 > 当前 git 仓库的远端，
# 远端里名为 upstream 的排在 origin 前面。这正是线上出问题的原因：fork 里 ap-sync.sh 加了 upstream 远端，
# 不显式指定仓库，gh 就把上游当成默认仓库。
#
# 环境变量：
#   STUB_DIR       状态目录（必填）
#   STUB_READONLY  空格分隔的 owner/name，对它们的写操作返回 403（模拟令牌只能写 fork）
# 记录：$STUB_DIR/calls.log 每行 "gh <参数>"；$STUB_DIR/repos.log 每行 "<解析出的仓库> <子命令>"。
# 仓库目录里的文件：releases.json、asset-<tag>.json、issues.json、labels、issue-<n>.comments。
set -u
: "${STUB_DIR:?STUB_DIR must point to the stub state directory}"

echo "gh $*" >>"$STUB_DIR/calls.log"
args=("$@")
repo=${GH_REPO:-}
jqexpr=
title=
body_file=
label=
for ((i = 0; i < ${#args[@]}; i++)); do
  case ${args[i]} in
    -R | --repo) repo=${args[i + 1]} ;;
    --jq) jqexpr=${args[i + 1]} ;;
    --title) title=${args[i + 1]} ;;
    --body-file) body_file=${args[i + 1]} ;;
    --label) label=${args[i + 1]} ;;
  esac
done
if [[ -z $repo ]]; then
  for name in upstream origin; do
    if url=$(git remote get-url "$name" 2>/dev/null); then
      url=${url%.git}
      repo=$(basename "$(dirname "$url")")/$(basename "$url")
      break
    fi
  done
fi
echo "${repo:-<none>} $1 $2" >>"$STUB_DIR/repos.log"
[[ -n $repo ]] || {
  echo "gh stub: no repository could be resolved" >&2
  exit 1
}

case "$1 $2" in
  "release create" | "release edit" | "release delete" | "issue create" | "issue comment" | "issue close" | "label create")
    for ro in ${STUB_READONLY:-}; do
      if [[ $ro == "$repo" ]]; then
        echo "HTTP 403: Resource not accessible by integration (https://api.github.com/repos/$repo)" >&2
        exit 1
      fi
    done
    ;;
esac

d=$STUB_DIR/repos/${repo/\//__}
mkdir -p "$d"
[[ -f $d/releases.json ]] || echo '[]' >"$d/releases.json"
[[ -f $d/issues.json ]] || echo '[]' >"$d/issues.json"
emit() { if [[ -n $jqexpr ]]; then jq -r "$jqexpr"; else cat; fi; }

case "$1 $2" in
  "release list") emit <"$d/releases.json" ;;
  "release download")
    [[ -f $d/asset-$3.json ]] || {
      echo "release not found" >&2
      exit 1
    }
    cat "$d/asset-$3.json"
    ;;
  "label create") echo "$3" >>"$d/labels" ;;
  "issue list") jq -c '[.[] | select((.state // "open") == "open") | {number, title}]' "$d/issues.json" | emit ;;
  "issue create")
    # 和真的 gh 一样：标签不存在时失败
    if [[ -n $label ]] && ! grep -qxF "$label" "$d/labels" 2>/dev/null; then
      echo "could not add label: '$label' not found" >&2
      exit 1
    fi
    n=$(jq '[.[].number] | (max // 0) + 1' "$d/issues.json")
    jq --argjson n "$n" --arg t "$title" --rawfile b "$body_file" \
      '. + [{number: $n, title: $t, state: "open", body: $b}]' "$d/issues.json" >"$d/issues.json.new"
    mv "$d/issues.json.new" "$d/issues.json"
    echo "https://github.com/$repo/issues/$n"
    ;;
  "issue comment") cat "$body_file" >>"$d/issue-$3.comments" ;;
  "issue close")
    jq --argjson n "$3" 'map(if .number == $n then .state = "closed" else . end)' "$d/issues.json" >"$d/issues.json.new"
    mv "$d/issues.json.new" "$d/issues.json"
    ;;
  *) ;;
esac
