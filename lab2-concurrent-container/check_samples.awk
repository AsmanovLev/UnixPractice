# check_samples.awk — анализ снимков каталога, которые делает monitor.sh.
#
# Вход (TSV): t <TAB> name <TAB> id <TAB> seq
# Все строки с одинаковым t относятся к одному снимку каталога.
#
# Проверки (нарушения):
#   1) seq одного владельца для одного имени не должен убывать;
#   2) одновременно существующих файлов не должно быть больше числа контейнеров.
# Информационно (не нарушение):
#   3) смена владельца имени — нормальна, имя честно освобождается и занимается
#      другим контейнером; счётчик печатается как owner_changes.
#      Детерминированный детектор гонки живёт в entrypoint.sh (проверка
#      содержимого файла перед удалением -> "error=stolen").
#
# MAXFILES передаётся через -v MAXFILES=N.
# Код возврата: 0 — чисто, 1 — есть нарушения.

BEGIN {
	FS = "\t"
	last_t = ""
	nfiles = 0
	maxfiles = 0
	changes = 0
	badseq = 0
}

{
	t = $1
	name = $2
	id = $3
	seq = $4 + 0

	if (t != last_t) {
		# закрываем предыдущий снимок
		for (nm in cur) {
			if (nm in prev && prev[nm] != cur[nm]) changes++
		}
		if (nfiles > maxfiles) maxfiles = nfiles
		delete prev
		for (nm in cur) prev[nm] = cur[nm]
		delete cur
		last_t = t
		nfiles = 0
	}

	cur[name] = id
	nfiles++

	key = id SUBSEP name
	if (key in lastseq && seq < lastseq[key]) {
		badseq++
		printf "violation: у id=%s имя %s: seq уменьшился %d -> %d\n", id, name, lastseq[key], seq
	}
	lastseq[key] = seq
}

END {
	if (nfiles > maxfiles) maxfiles = nfiles
	for (nm in cur) {
		if (nm in prev && prev[nm] != cur[nm]) changes++
	}
	printf "samples: max_files=%d owner_changes=%d bad_seq=%d", maxfiles, changes, badseq
	if (MAXFILES != "") printf " (лимит %d)", MAXFILES
	printf "\n"

	viol = badseq
	if (MAXFILES != "" && maxfiles > MAXFILES) {
		printf "violation: одновременно файлов %d > %d контейнеров\n", maxfiles, MAXFILES
		viol++
	}
	exit (viol > 0)
}
