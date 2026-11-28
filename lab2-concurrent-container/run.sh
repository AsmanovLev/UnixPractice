#!/bin/sh
# run.sh — сборка образа и запуск N контейнеров на общем томе.
#
#   ./run.sh [N] [СЕКУНД]
#
# N по умолчанию 10, время работы по умолчанию 15 с.
# Печатает сводку и путь к каталогу с логами контейнеров.

set -u

N=${1:-10}
SECS=${2:-15}

if [ -n "${ENGINE:-}" ]; then
	:
elif command -v podman >/dev/null 2>&1; then
	ENGINE=podman
elif command -v docker >/dev/null 2>&1; then
	ENGINE=docker
else
	echo "run.sh: не найден ни podman, ни docker" >&2
	exit 1
fi

here=$(cd -- "$(dirname -- "$0")" && pwd)
IMAGE=${IMAGE:-lab2-concurrent:latest}
VOLUME=${VOLUME:-lab2data}
LOGDIR=${LOGDIR:-$here/logs}
PREFIX=${PREFIX:-lab2}

echo "движок: $ENGINE, контейнеров: $N, время: $SECS с"

$ENGINE build -t "$IMAGE" "$here" >/dev/null || { echo "сборка образа не удалась" >&2; exit 1; }
$ENGINE volume inspect "$VOLUME" >/dev/null 2>&1 || $ENGINE volume create "$VOLUME" >/dev/null

rm -rf -- "$LOGDIR"
mkdir -p "$LOGDIR"

i=1
while [ "$i" -le "$N" ]; do
	name=$PREFIX-$i
	$ENGINE rm -f "$name" >/dev/null 2>&1
	$ENGINE run -d --name "$name" -v "$VOLUME:/data" "$IMAGE" >/dev/null || {
		echo "не удалось запустить $name" >&2
		exit 1
	}
	i=$((i + 1))
done

echo "запущено $N контейнеров, ждём $SECS с..."
sleep "$SECS"

i=1
while [ "$i" -le "$N" ]; do
	name=$PREFIX-$i
	$ENGINE logs "$name" >"$LOGDIR/$name.log" 2>&1
	$ENGINE stop -t 1 "$name" >/dev/null 2>&1
	$ENGINE rm -f "$name" >/dev/null 2>&1
	i=$((i + 1))
done

echo "содержимое тома:"
$ENGINE run --rm -v "$VOLUME:/data" "$IMAGE" sh -c 'ls -a /data | grep -v "^\.$\|^\.\.$" | sed "s/^/  /"' 2>/dev/null |
	head -20

claims=$(cat "$LOGDIR"/*.log | grep -c 'event=claim' || true)
releases=$(cat "$LOGDIR"/*.log | grep -c 'event=release' || true)
errors=$(cat "$LOGDIR"/*.log | grep -c '^error=' || true)
printf 'claims=%s releases=%s errors=%s\nлоги: %s\n' "$claims" "$releases" "$errors" "$LOGDIR"
