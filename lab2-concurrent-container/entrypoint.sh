#!/bin/sh

set -u

DATA_DIR=${DATA_DIR:-/data}
ITERATIONS=${ITERATIONS:-0}
DELAY=${DELAY:-1}
MAX_NAME=${MAX_NAME:-999}

if [ -z "${CONTAINER_ID:-}" ]; then
	CONTAINER_ID=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
fi
ID=$CONTAINER_ID

mkdir -p -- "$DATA_DIR" 2>/dev/null || {
	echo "entrypoint: каталог $DATA_DIR недоступен" >&2
	exit 1
}

LOCK_FILE=$DATA_DIR/.lock
exec 9>>"$LOCK_FILE" || {
	echo "entrypoint: не удалось открыть $LOCK_FILE" >&2
	exit 1
}

now() {
	read -r t _ < /proc/uptime
	printf '%s' "$t"
}

say() {
	printf 'event=%s t=%s id=%s name=%s seq=%s\n' "$1" "$(now)" "$ID" "$2" "$3"
}

trap 'exit 0' INT TERM HUP

SEQ=0
done_cycles=0

while :; do
	SEQ=$((SEQ + 1))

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
		if (set -C; printf '%s %s\n' "$ID" "$SEQ" >"$DATA_DIR/$name") 2>/dev/null; then
			rc=0
		fi
	fi

	flock -u 9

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

	if read -r cur_id cur_seq <"$DATA_DIR/$name" 2>/dev/null &&
		[ "$cur_id" = "$ID" ] && [ "$cur_seq" = "$SEQ" ]; then
		say release "$name" "$SEQ"
		rm -f -- "$DATA_DIR/$name"
	else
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
