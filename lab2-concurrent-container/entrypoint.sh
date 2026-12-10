#!/bin/sh

set -u

DATA_DIR=${DATA_DIR:-/data}
LOCK=$DATA_DIR/.lock

ID=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')

mkdir -p -- "$DATA_DIR" || exit 1
exec 9>>"$LOCK" || exit 1

SEQ=0
while :; do
	SEQ=$((SEQ + 1))

	flock -x 9

	name=
	i=1
	while [ "$i" -le 999 ]; do
		cand=$(printf '%03d' "$i")
		if [ ! -e "$DATA_DIR/$cand" ]; then
			name=$cand
			break
		fi
		i=$((i + 1))
	done

	created=0
	if [ -n "$name" ]; then
		if (set -C; printf '%s %s\n' "$ID" "$SEQ" >"$DATA_DIR/$name") 2>/dev/null; then
			created=1
		fi
	fi

	flock -u 9

	if [ "$created" -eq 0 ]; then
		echo "не удалось создать файл" >&2
		sleep 1
		continue
	fi

	echo "создан файл $name (id $ID, номер $SEQ)"
	sleep 1

	read -r fid fseq <"$DATA_DIR/$name" 2>/dev/null || true
	if [ "${fid:-}" = "$ID" ] && [ "${fseq:-}" = "$SEQ" ]; then
		rm -f -- "$DATA_DIR/$name"
		echo "удалён файл $name (id $ID, номер $SEQ)"
	else
		echo "файл $name изменён извне" >&2
	fi

	sleep 1
done
