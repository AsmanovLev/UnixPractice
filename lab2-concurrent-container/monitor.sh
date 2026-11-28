#!/bin/sh
# monitor.sh — наблюдает за каталогом общего тома и печатает снимки:
#   sample t=<время> name=<имя> id=<идентификатор из файла> seq=<номер>
#
# Используется в тестах, чтобы поймать гонку: если бы два контейнера
# одновременно считали одно имя свободным, содержимое файла с этим именем
# «перещёлкивалось» бы с одного идентификатора на другой, не исчезая.
set -u

DATA_DIR=${DATA_DIR:-/data}
DURATION=${DURATION:-0}   # 0 — бесконечно
STEP=${STEP:-0.05}

now() {
	read -r t _ < /proc/uptime
	printf '%s' "$t"
}

end=0
if [ "$DURATION" -gt 0 ] 2>/dev/null; then
	read -r start _ < /proc/uptime
	end=$((start + DURATION))
fi

while :; do
	if [ "$end" -gt 0 ] 2>/dev/null; then
		read -r t _ < /proc/uptime
		[ "${t%.*}" -ge "$end" ] && break
	fi

	t=$(now)
	for f in "$DATA_DIR"/[0-9][0-9][0-9]; do
		[ -f "$f" ] || continue
		read -r fid fseq < "$f" 2>/dev/null || continue
		printf 'sample t=%s name=%s id=%s seq=%s\n' \
			"$t" "${f##*/}" "$fid" "${fseq:-?}"
	done
	sleep "$STEP"
done
echo "monitor done"
