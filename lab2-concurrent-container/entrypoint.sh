#!/bin/sh
# entrypoint.sh — конкурентное управление файлами в общем томе.
#
# Контейнер бесконечно (или ITERATIONS раз) выполняет поочерёдно две операции
# с задержкой DELAY секунд между ними:
#   1) создаёт в общем томе файл с первым незанятым именем из 001, 002, 003, ...
#      и пишет в него свой идентификатор и порядковый номер файла;
#   2) удаляет этот файл.
#
# Определение свободного имени и создание файла выполняются как одна атомарная
# операция под эксклюзивной блокировкой flock на служебном файле .lock.
# Сама операция максимально короткая: перебор имён + один open(O_CREAT|O_EXCL).
#
# Переменные окружения:
#   DATA_DIR     каталог общего тома (по умолчанию /data)
#   CONTAINER_ID идентификатор; по умолчанию 16 случайных hex-символов
#   ITERATIONS   число циклов, 0 — бесконечно (по умолчанию 0)
#   DELAY        задержка между операциями в секундах (по умолчанию 1)
#   MAX_NAME     верхняя граница имён (по умолчанию 999)

set -u

DATA_DIR=${DATA_DIR:-/data}
ITERATIONS=${ITERATIONS:-0}
DELAY=${DELAY:-1}
MAX_NAME=${MAX_NAME:-999}

if [ -z "${CONTAINER_ID:-}" ]; then
	# 8 случайных байт из ядра, без внешних утилит кроме od
	CONTAINER_ID=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
fi
ID=$CONTAINER_ID

mkdir -p -- "$DATA_DIR" 2>/dev/null || {
	echo "entrypoint: каталог $DATA_DIR недоступен" >&2
	exit 1
}

LOCK_FILE=$DATA_DIR/.lock
# дескриптор 9 живёт всё время работы и используется для flock
exec 9>>"$LOCK_FILE" || {
	echo "entrypoint: не удалось открыть $LOCK_FILE" >&2
	exit 1
}

# монотонное время с сантисекундной точностью (busybox date %N не умеет)
now() {
	read -r t _ < /proc/uptime
	printf '%s' "$t"
}

say() {
	# kind name seq
	printf 'event=%s t=%s id=%s name=%s seq=%s\n' "$1" "$(now)" "$ID" "$2" "$3"
}

# аккуратная остановка: по сигналу просто выходим (текущий файл может остаться —
# это штатное поведение, том не обязан быть пустым после остановки контейнера)
trap 'exit 0' INT TERM HUP

SEQ=0
done_cycles=0

while :; do
	SEQ=$((SEQ + 1))

	# --- атомарная операция: найти первое незанятое имя и создать файл --------
	flock -x 9

	name=
	i=1
	while [ "$i" -le "$MAX_NAME" ]; do
		cand=$(printf '%03d' "$i")
		if [ ! -e "$DATA_DIR/$cand" ]; then
			name=$cand
			break
		fi
		i=$((i + 1))
	done

	rc=1
	if [ -n "$name" ]; then
		# set -C (noclobber) — создание строго нового файла, без перезаписи
		if (set -C; printf '%s %s\n' "$ID" "$SEQ" >"$DATA_DIR/$name") 2>/dev/null; then
			rc=0
		fi
	fi

	flock -u 9
	# --- конец атомарной операции ---------------------------------------------

	if [ "$rc" -ne 0 ]; then
		if [ -z "$name" ]; then
			printf 'error=no-free-name t=%s id=%s seq=%s\n' "$(now)" "$ID" "$SEQ" >&2
		else
			printf 'error=claim-failed t=%s id=%s name=%s seq=%s\n' \
				"$(now)" "$ID" "$name" "$SEQ" >&2
		fi
		sleep "$DELAY"
		continue
	fi

	say claim "$name" "$SEQ"
	sleep "$DELAY"

	# Перед удалением убеждаемся, что файл всё ещё наш: если бы имя было
	# захвачено дважды (гонка), в файле лежал бы чужой идентификатор.
	# Это детерминированный детектор гонки, не зависящий от частоты сэмплирования.
	if read -r cur_id cur_seq <"$DATA_DIR/$name" 2>/dev/null &&
		[ "$cur_id" = "$ID" ] && [ "$cur_seq" = "$SEQ" ]; then
		# Порядок важен: сначала событие release, затем удаление.
		# Тогда любой захват этого имени другим контейнером будет
		# залогирован позже нашего release, и порядок событий в логах
		# всегда согласован с порядком действий (без «дрожания» на
		# границе секунды).
		say release "$name" "$SEQ"
		rm -f -- "$DATA_DIR/$name"
	else
		# чужой файл не трогаем — он принадлежит другому контейнеру
		printf 'error=stolen t=%s id=%s name=%s seq=%s\n' \
			"$(now)" "$ID" "$name" "$SEQ" >&2
	fi
	sleep "$DELAY"

	done_cycles=$((done_cycles + 1))
	if [ "$ITERATIONS" -gt 0 ] && [ "$done_cycles" -ge "$ITERATIONS" ]; then
		break
	fi
done

printf 'done=1 t=%s id=%s cycles=%s\n' "$(now)" "$ID" "$done_cycles"
exit 0
