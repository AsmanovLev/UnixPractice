# check_events.awk — проверка событий захвата/освобождения имён в томе.
#
# Вход (TSV, ОТСОРТИРОВАННЫЙ по t, при равенстве t — сначала release):
#     t <TAB> claim|release <TAB> id <TAB> name <TAB> seq
#
# Проверки:
#   1) ни один идентификатор не захватывает имя, занятое живым владельцем;
#   2) освобождение всегда делает текущий владелец имени;
#   3) seq у каждого идентификатора идёт 1,2,3,... без пропусков и повторов.
#
# Владелец считается «ушедшим», если его последнее событие не позже момента
# захвата: тест гасит контейнеры посреди цикла, и файл может остаться в томе.
# Такое имя освобождается без нарушения.
#
# Выход: строки "violation: ..." и итог "stats: ...".
# Код возврата: 0 — нарушений нет, 1 — есть.

BEGIN { FS = "\t"; n = 0 }

NF >= 5 {
	n++
	t[n] = $1 + 0
	kind[n] = $2
	id[n] = $3
	name[n] = $4
	seq[n] = $5 + 0
	end[id[n]] = t[n]   # input отсортирован: последнее значение — максимальное
}

function gone(who, when,  last) {
	last = end[who]
	return (last != "" && last <= when + 0.005)
}

END {
	bad = 0

	for (i = 1; i <= n; i++) {
		if (kind[i] == "release") {
			if (owner[name[i]] == id[i]) {
				owner[name[i]] = ""
			} else if (owner[name[i]] != "" && !gone(owner[name[i]], t[i])) {
				printf "violation: release имени %s сделал %s, а владелец %s (t=%.2f)\n", \
					name[i], id[i], owner[name[i]], t[i]
				bad++
			}
			continue
		}

		# claim
		if (owner[name[i]] != "" && owner[name[i]] != id[i]) {
			if (gone(owner[name[i]], t[i])) {
				owner[name[i]] = ""      # владелец остановлен, имя свободно
			} else {
				printf "violation: имя %s занято %s, но захвачено %s (t=%.2f)\n", \
					name[i], owner[name[i]], id[i], t[i]
				bad++
			}
		}
		if (owner[name[i]] == "") owner[name[i]] = id[i]

		want = seqmax[id[i]] + 1
		if (seq[i] != want) {
			printf "violation: id=%s seq=%d, ожидался %d (t=%.2f)\n", id[i], seq[i], want, t[i]
			bad++
		}
		if (seq[i] > seqmax[id[i]]) seqmax[id[i]] = seq[i]
		claims[id[i]]++
		nclaims++
	}

	printf "stats: claims=%d ids=%d violations=%d\n", nclaims, length(claims), bad
	exit (bad > 0)
}
