#!/bin/sh

set -eu

N=${1:-10}
SECS=${2:-15}

IMAGE=lab2-concurrent
VOLUME=lab2data

docker build -t "$IMAGE" . >/dev/null
docker volume create "$VOLUME" >/dev/null 2>&1 || true

i=1
while [ "$i" -le "$N" ]; do
	docker rm -f "lab2w$i" >/dev/null 2>&1 || true
	docker run -d --name "lab2w$i" -v "$VOLUME:/data" "$IMAGE" >/dev/null
	i=$((i + 1))
done

echo "запущено контейнеров: $N, ждём $SECS с"
sleep "$SECS"

i=1
while [ "$i" -le "$N" ]; do
	docker logs "lab2w$i" 2>&1
	i=$((i + 1))
done

i=1
while [ "$i" -le "$N" ]; do
	docker stop -t 1 "lab2w$i" >/dev/null 2>&1 || true
	docker rm -f "lab2w$i" >/dev/null 2>&1 || true
	i=$((i + 1))
done

echo "содержимое тома:"
docker run --rm -v "$VOLUME:/data" --entrypoint /bin/sh "$IMAGE" -c 'ls -a /data'
