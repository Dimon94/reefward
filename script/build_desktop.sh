#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

case "${1-}" in
    darwin/arm64|linux/amd64) name=kitmesh ;;
    windows/amd64) name=kitmesh.exe ;;
    *) echo "不支持的桌面目标 ${1-}。请选择 darwin/arm64、windows/amd64 或 linux/amd64。" >&2; exit 2 ;;
esac
export GOOS="${1%/*}" GOARCH="${1#*/}" CGO_ENABLED=0

if [ "${2-}" = "--deps" ]; then
    go build -mod=readonly ./internal/personal github.com/egoist/mygo github.com/egoist/mygo/ui
    echo "$1 共享合同与 MyGo 编译通过，未构建应用。"
    exit 0
fi

output=".build/desktop/$1/$name"
tags=mygo_nowebview
if [ "${2-}" = "--automation" ]; then
    tags="$tags,kitmesh_automation"
    output=".build/desktop/$1/automation/$name"
fi
go build -mod=readonly -tags "$tags" -o "$output" ./cmd/kitmesh
printf '%s\n' "$output"
