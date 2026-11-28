#!/bin/sh
# tests.sh — проверки лабораторной работы 2 (конкурентный контейнер).
#
# Уровень A (всегда): тот же entrypoint.sh запускается 50 процессами на обычном
#   каталоге с монитором — проверяется отсутствие гонок без контейнеров.
# Уровень B (если есть podman/docker): 1, 10 и 50 контейнеров на общем томе.
#
# Запуск: sh tests.sh [--local-only]

set -u

here=$(cd -- "$(dirname -- "$0")" && pwd)
local_only=0
[ "${1:-}" = "--local-only" ] && local_only=1

total=0
fails=0
ok() { total=$((total + 1)); printf 'ok   %s\n' "$1"; }
bad() { total=$((total + 1)); fails=$((fails + 1)); printf 'FAIL %s\n' "$1"; }
check() { # описание ожидание факт
	if [ "$2" = "$3" ]; then ok "$1 ($3)"; else bad "$1: ожидалось '$2', получено '$3'"; fi
}

work=$(mktemp -d)
ENGINE=

# уборка: временный каталог + все контейнеры lab2* (чтобы повторный запуск
# не наткнулся на старые имена и не подмешал чужие логи)
finish() {
	rc=$?
	if [ -n "$ENGINE" ]; then
		$ENGINE ps -a --format '{{.Names}}' 2>/dev/null | grep -E '^lab2' |
			xargs -r $ENGINE rm -f >/dev/null 2>&1
	fi
	rm -rf -- "$work"
	exit "$rc"
}
trap finish EXIT HUP INT TERM

# ---------------------------------------------------------------------------
# подготовка логов: превращаем строки логов в TSV
# ---------------------------------------------------------------------------
to_events() { # файлы логов -> TSV "t kind id name seq"
	awk '
		/^event=(claim|release) / {
			delete kv
			for (i = 1; i <= NF; i++) { split($i, p, "="); kv[p[1]] = p[2] }
			print kv["t"] "\t" kv["event"] "\t" kv["id"] "\t" kv["name"] "\t" kv["seq"]
		}
	' "$@"
}

to_samples() { # лог монитора -> TSV "t name id seq"
	awk '
		/^sample / {
			delete kv
			for (i = 1; i <= NF; i++) { split($i, p, "="); kv[p[1]] = p[2] }
			print kv["t"] "\t" kv["name"] "\t" kv["id"] "\t" kv["seq"]
		}
	' "$@"
}

analyse() { # каталог с логами, число участников
	logdir=$1
	n=$2
	to_events "$logdir"/*.log >"$work/events.raw"
	# сортировка по времени, при равенстве — сначала release
	LC_ALL=C sort -t "$(printf '\t')" -k1,1g -k2,2r "$work/events.raw" >"$work/events.tsv"
	to_samples "$logdir/monitor.log" >"$work/samples.tsv"

	claim_lines=$(wc -l <"$work/events.tsv" | tr -d ' ')
	if [ "$claim_lines" -gt 0 ]; then
		ok "события захвата/освобождения зафиксированы ($claim_lines строк)"
	else
		bad "события не найдены — тест бесполезен"
	fi

	errlines=$(cat "$logdir"/*.log | grep -c '^error=' || true)
	check "нет ни одной украденной записи (error=stolen/claim-failed)" 0 "$errlines"

	out=$(awk -f "$here/check_events.awk" "$work/events.tsv")
	rc=$?
	printf '%s\n' "$out" | sed 's/^/     /'
	if [ "$rc" -eq 0 ]; then
		ok "события согласованы: имена не пересекаются, seq без пропусков"
	else
		bad "нарушения в событиях захвата (см. выше)"
	fi

	out=$(awk -v MAXFILES="$n" -f "$here/check_samples.awk" "$work/samples.tsv")
	rc=$?
	printf '%s\n' "$out" | sed 's/^/     /'
	if [ "$rc" -eq 0 ]; then
		ok "монитор: файлов не больше $n, seq не убывает"
	else
		bad "монитор увидел превышение числа файлов или убывание seq"
	fi
}

# ===========================================================================
# Уровень A: 50 параллельных процессов на обычном каталоге
# ===========================================================================
echo "== A. 50 параллельных процессов (без контейнеров)"
A=$work/A
mkdir -p "$A/data"

DATA_DIR=$A/data STEP=0.02 sh "$here/monitor.sh" >"$A/monitor.log" 2>&1 &
monpid=$!

pids=
i=1
while [ "$i" -le 50 ]; do
	DATA_DIR=$A/data ITERATIONS=20 DELAY=0.05 sh "$here/entrypoint.sh" >"$A/w$i.log" 2>&1 &
	pids="$pids $!"
	i=$((i + 1))
done

local_fail=0
for p in $pids; do
	wait "$p" || local_fail=$((local_fail + 1))
done
kill "$monpid" 2>/dev/null
wait "$monpid" 2>/dev/null
check "все 50 процессов завершились успешно" 0 "$local_fail"

cycles=$(cat "$A"/w*.log | grep -c '^done=1')
check "процессов дошло до конца" 50 "$cycles"

analyse "$A" 50

# каталог должен остаться пустым (кроме .lock): каждая итерация удаляет свой файл
leftovers=$(ls -a "$A/data" | grep -v -e '^\.$' -e '^\.\.$' -e '^\.lock$' | wc -l | tr -d ' ')
check "после прогона в каталоге нет файлов данных" 0 "$leftovers"

[ "$local_only" -eq 1 ] && {
	echo
	printf 'итого: %d, провалов: %d\n' "$total" "$fails"
	[ "$fails" -eq 0 ]
	exit $?
}

# ===========================================================================
# Уровень B: контейнеры на общем томе
# ===========================================================================
if [ -n "${ENGINE:-}" ]; then
	:
elif command -v podman >/dev/null 2>&1; then
	ENGINE=podman
elif command -v docker >/dev/null 2>&1; then
	ENGINE=docker
else
	echo
	echo "podman/docker не найден — уровень B пропущен"
	printf 'итого: %d, провалов: %d\n' "$total" "$fails"
	[ "$fails" -eq 0 ]
	exit $?
fi

IMAGE=lab2-concurrent:test
VOLUME=lab2test-vol

# перед уровнем B подчищаем всё от предыдущих прогонов
echo "== B. очистка старых контейнеров/томов"
$ENGINE ps -a --format '{{.Names}}' | grep -E '^lab2' | xargs -r $ENGINE rm -f >/dev/null 2>&1
$ENGINE volume rm -f "$VOLUME" >/dev/null 2>&1
ok "старые контейнеры lab2* и том $VOLUME удалены"

echo "== B. сборка образа ($ENGINE)"
if $ENGINE build -t "$IMAGE" "$here" >"$work/build.log" 2>&1; then
	ok "образ собран"
else
	bad "образ не собрался (см. $work/build.log)"
	printf 'итого: %d, провалов: %d\n' "$total" "$fails"
	exit 1
fi

scale_test() { # N секунд
	n=$1
	secs=$2
	d=$work/B$n
	mkdir -p "$d"

	$ENGINE rm -f "lab2mon" >/dev/null 2>&1
	$ENGINE volume rm -f "$VOLUME" >/dev/null 2>&1
	$ENGINE volume create "$VOLUME" >/dev/null

	$ENGINE run -d --name lab2mon --entrypoint /usr/local/bin/monitor.sh \
		-e DATA_DIR=/data -e STEP=0.02 -v "$VOLUME:/data" "$IMAGE" >/dev/null || {
		bad "не удалось запустить монитор"
		return
	}

	i=1
	start_fail=0
	while [ "$i" -le "$n" ]; do
		# запускаем пачками по 10 — иначе последовательный podman run
		# на 50 контейнерах занимает минуты
		j=0
		while [ "$j" -lt 10 ] && [ "$i" -le "$n" ]; do
			$ENGINE run -d --name "lab2w$i" -e DELAY=1 -v "$VOLUME:/data" "$IMAGE" >/dev/null 2>&1 &
			j=$((j + 1))
			i=$((i + 1))
		done
		wait
	done
	# проверяем, что все контейнеры живы
	running=$($ENGINE ps --format '{{.Names}}' | grep -c "^lab2w" || true)
	[ "$running" -eq "$n" ] || start_fail=$((n - running))
	check "$n контейнеров запущено" 0 "$start_fail"

	sleep "$secs"

	i=1
	while [ "$i" -le "$n" ]; do
		$ENGINE logs "lab2w$i" >"$d/w$i.log" 2>&1
		i=$((i + 1))
	done

	# останавливаем всех одной пачкой и потом удаляем (быстрее, чем stop+rm по одному)
	i=1
	while [ "$i" -le "$n" ]; do
		$ENGINE stop -t 1 "lab2w$i" >/dev/null 2>&1 &
		j=$((j + 1))
		if [ "$j" -ge 10 ]; then j=0; wait; fi
		i=$((i + 1))
	done
	wait
	i=1
	while [ "$i" -le "$n" ]; do
		$ENGINE rm -f "lab2w$i" >/dev/null 2>&1 &
		j=$((j + 1))
		if [ "$j" -ge 10 ]; then j=0; wait; fi
		i=$((i + 1))
	done
	wait

	$ENGINE logs lab2mon >"$d/monitor.log" 2>&1
	$ENGINE stop -t 1 lab2mon >/dev/null 2>&1
	$ENGINE rm -f lab2mon >/dev/null 2>&1

	analyse "$d" "$n"
}

echo "== B1. 1 контейнер, 6 с"
scale_test 1 6
echo "== B2. 10 контейнеров, 8 с"
scale_test 10 8
echo "== B3. 50 контейнеров, 12 с"
scale_test 50 12

# том после остановки: содержимое всех оставшихся файлов должно быть корректным
echo "== B4. проверка содержимого тома"
bad_content=$($ENGINE run --rm -v "$VOLUME:/data" --entrypoint /bin/sh "$IMAGE" -c '
	bad=0
	for f in /data/[0-9][0-9][0-9]; do
		[ -f "$f" ] || continue
		set -- $(cat "$f")
		[ $# -eq 2 ] || { bad=$((bad+1)); continue; }
		case $1 in *[!0-9a-f]*) bad=$((bad+1));; esac
		case $2 in ""|*[!0-9]*) bad=$((bad+1));; esac
	done
	echo $bad' 2>/dev/null | tail -1)
	check "все файлы в томе содержат '<id> <seq>'" 0 "${bad_content:-1}"

$ENGINE volume rm -f "$VOLUME" >/dev/null 2>&1

echo
printf 'итого: %d, провалов: %d\n' "$total" "$fails"
[ "$fails" -eq 0 ]
