#!/bin/sh
# build.sh — статическая сборка всех бинарников сервиса в ./dist
set -eu

here=$(cd -- "$(dirname -- "$0")" && pwd)
cd "$here"

need=$(command -v go || true)
[ -n "$need" ] || { echo "build.sh: не найден go" >&2; exit 1; }

rm -rf dist
mkdir -p dist

# CGO_ENABLED=0 + netgo: чистые статические бинарники, работающие в scratch
export CGO_ENABLED=0
export GOOS=linux
export GOARCH=${GOARCH:-amd64}

for cmd in broker worker api lb; do
	echo "== go build ./cmd/$cmd"
	go build -trimpath -tags netgo -ldflags "-s -w" -o "dist/$cmd" "./cmd/$cmd"
done

file dist/* 2>/dev/null || ls -l dist
