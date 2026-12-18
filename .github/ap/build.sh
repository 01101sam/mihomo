#!/usr/bin/env bash
# 构建一个平台的 mihomo，参数和上游 Makefile 的 GOBUILD 一致：
#   CGO_ENABLED=0 go build -tags with_gvisor -trimpath -ldflags '-X Version -X BuildTime -w -s -buildid='
# 用法：在 mihomo 源码目录里运行  build.sh <goos> <goarch> <version> <out-dir>
# 产出 <out-dir>/mihomo-<goos>-<goarch>[.exe].gz（windows 带 .exe）。
# GOAMD64 不设置，用 Go 默认的 v1，保证老 CPU 能跑（上游的 amd64 产物是 v3）。
set -euo pipefail

goos=${1:?goos}
goarch=${2:?goarch}
version=${3:?version}
out=${4:?out-dir}

name=mihomo-$goos-$goarch
[[ $goos == windows ]] && name=$name.exe

# 仓库里提交的 component/ca/ca-certificates.crt 是空文件，上游 CI 构建前用系统 CA 覆盖它，
# 让产物自带根证书（在没有系统证书库的环境里也能校验 TLS）。这里照做，只改工作区，不提交。
cp -f "${AP_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}" component/ca/ca-certificates.crt

mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

CGO_ENABLED=0 GOOS=$goos GOARCH=$goarch go build -tags with_gvisor -trimpath \
  -ldflags "-X 'github.com/metacubex/mihomo/constant.Version=$version' -X 'github.com/metacubex/mihomo/constant.BuildTime=$(date -u)' -w -s -buildid=" \
  -o "$tmp/$name" .

gzip -9 -n -c "$tmp/$name" >"$out/$name.gz"
echo "built $out/$name.gz"
