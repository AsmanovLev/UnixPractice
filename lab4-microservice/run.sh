#!/bin/sh
# run.sh — поднять сервис: брокер + N реплик воркеров + api + балансировщик.
#
#   ./run.sh [N]
#
# После запуска:
#   http://127.0.0.1:8080/jobs       — асинхронные задачи (api)
#   http://127.0.0.1:8081/compute    — синхронные запросы через балансировщик

set -eu

N=${1:-5}
here=$(cd -- "$(dirname -- "$0")" && pwd)
cd "$here"

if command -v podman-compose >/dev/null 2>&1; then
	COMPOSE=podman-compose
elif docker compose version >/dev/null 2>&1; then
	COMPOSE="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
	COMPOSE=docker-compose
else
	echo "run.sh: не найден compose (podman-compose / docker compose)" >&2
	exit 1
fi

sh ./build.sh
podman build -t lab4-micro:latest . 2>/dev/null || docker build -t lab4-micro:latest .

# shellcheck disable=SC2086
$COMPOSE up -d --scale "worker=$N"

echo "ждём готовности..."
i=0
while [ "$i" -lt 30 ]; do
	if curl -fsS http://127.0.0.1:8080/healthz >/dev/null 2>&1 &&
		curl -fsS http://127.0.0.1:8081/healthz >/dev/null 2>&1; then
		break
	fi
	i=$((i + 1))
	sleep 1
done

echo "api:      http://127.0.0.1:8080/jobs"
echo "lb:       http://127.0.0.1:8081/compute"
echo "статистика:"
curl -fsS http://127.0.0.1:8080/stats && echo
curl -fsS http://127.0.0.1:8081/healthz && echo
echo "остановить: $COMPOSE down -v"
