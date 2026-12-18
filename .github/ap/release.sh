#!/usr/bin/env bash
# 把一个通道的构建产物发布成 GitHub release。
# 用法：AP_RECORD='<ap-sync.sh 输出的 record>' release.sh <dist-dir>
# dist-dir 里要有 5 个程序资产（mihomo-<os>-<arch>.gz）。本脚本补上 SHA256SUMS 和 ap-release.json。
#
# 先建草稿、传完全部资产，最后才发布：ap-release.json 是下一次同步判断“要不要构建”的依据，
# 它只能在资产齐全之后才对外可见。重跑安全：已发布则跳过，遗留的草稿会被删掉重建。
# 需要环境变量 GH_TOKEN 和 GH_REPO（fork 自己的 owner/name，原因见 gh-real.sh）。
# 同名 release 已发布时，ap-release.json 一致才算重跑成功；不一致说明序号分配有误，直接失败而不是静默跳过。
set -euo pipefail

die() {
  printf 'release: error: %s\n' "$*" >&2
  exit 1
}

[[ -n ${GH_REPO:-} ]] || die "GH_REPO is required (owner/name of the fork); without it gh may resolve the upstream repository"

dist=${1:?dist-dir}
record=${AP_RECORD:?AP_RECORD is empty}

channel=$(jq -er '.channel' <<<"$record")
version=$(jq -er '.version' <<<"$record")
built_sha=$(jq -er '.builtSha' <<<"$record")
case $channel in
  alpha)
    prerelease=true
    latest=false
    ;;
  stable)
    prerelease=false
    latest=true
    ;;
  *) die "unknown channel: $channel" ;;
esac

assets=(mihomo-linux-amd64.gz mihomo-linux-arm64.gz mihomo-darwin-amd64.gz mihomo-darwin-arm64.gz mihomo-windows-amd64.exe.gz)
for a in "${assets[@]}"; do
  [[ -s $dist/$a ]] || die "missing asset: $dist/$a"
done

(cd "$dist" && sha256sum "${assets[@]}" >SHA256SUMS)
jq '{channel, version, upstreamRef, upstreamSha, patchIds, builtSha}' <<<"$record" >"$dist/ap-release.json"

notes=$(mktemp)
trap 'rm -f "$notes"' EXIT
{
  echo "通道：\`$channel\`"
  echo "上游：\`$(jq -r .upstreamRef <<<"$record")\`（\`$(jq -r .upstreamSha <<<"$record")\`）"
  echo "构建提交：\`$built_sha\`"
  echo "补丁 patch-id：\`$(jq -c .patchIds <<<"$record")\`"
  echo
  echo "校验：\`sha256sum -c SHA256SUMS\`；面板依赖 \`ap-release.json\` 判断是否落后上游。"
} >"$notes"

state=$(gh release list --limit 1000 --json tagName,isDraft |
  jq -r --arg t "$version" '.[] | select(.tagName == $t) | .isDraft')
case $state in
  false)
    # 序号分配错了（比如同名 release 其实是另一次构建）时，静默跳过会让新构建永远发不出去
    published=$(gh release download "$version" --pattern ap-release.json --output -)
    if [[ $(jq -Sc . <<<"$published") != "$(jq -Sc . "$dist/ap-release.json")" ]]; then
      die "release $version is already published with a different ap-release.json: $(jq -c . <<<"$published"); this build: $(jq -c . "$dist/ap-release.json")"
    fi
    echo "release $version is already published, nothing to do"
    exit 0
    ;;
  true)
    echo "removing stale draft $version"
    gh release delete "$version" --yes
    ;;
esac

create_args=(--draft --target "$built_sha" --title "$version" --notes-file "$notes")
[[ $prerelease == true ]] && create_args+=(--prerelease)
gh release create "$version" "${create_args[@]}" \
  "${assets[@]/#/$dist/}" "$dist/SHA256SUMS" "$dist/ap-release.json"
gh release edit "$version" --draft=false --prerelease="$prerelease" --latest="$latest"
echo "published $version"
