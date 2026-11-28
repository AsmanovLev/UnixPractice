#!/bin/sh
set -eu

here=$(cd -- "$(dirname -- "$0")" && pwd)
cd "$here"

need=$(command -v go || true)
[ -n "$need" ] || { echo "build.sh: не найден go" >&2; exit 1; }

rm -rf dist
mkdir -p dist

export CGO_ENABLED=0
export GOOS=linux
export GOARCH=${GOARCH:-amd64}

for cmd in broker worker api lb; do
	echo "== go build ./cmd/$cmd"
	go build -buildvcs=false -trimpath -tags netgo -ldflags "-s -w" -o "dist/$cmd" "./cmd/$cmd"
done

file dist/* 2>/dev/null || ls -l dist
