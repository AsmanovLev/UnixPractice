#!/bin/sh
# bs.sh — POSIX-совместимый скрипт сборки одного исходного файла.
#
# Что делает:
#   * определяет по расширению технологию (C / C++ / TeX);
#   * находит в тексте исходника комментарий вида "Output: <имя>";
#   * собирает во временном каталоге, созданном через mktemp;
#   * всегда (успех, ошибка, сигнал) удаляет временный каталог;
#   * кладёт готовый файл рядом с исходником под именем из комментария.
#
# Использование:
#   bs.sh [-v] [-k] ИСХОДНЫЙ_ФАЙЛ
#     -v  подробный вывод
#     -k  не удалять временный каталог (отладка), путь печатается в stderr
#
# Переменные окружения:
#   CC, CXX, PDFLATEX  — переопределение компиляторов
#   TMPDIR             — базовый каталог для mktemp
#
# Коды возврата (для каждого исхода — свой, информативный):
#    0 успех
#    1 ошибка компиляции/линковки C/C++
#    2 ошибка сборки TeX
#    3 исходный файл не существует / не читается
#    4 в исходнике нет заготовленного комментария "Output:"
#    5 не найден подходящий компилятор
#    6 недопустимое имя конечного файла
#    7 не удалось создать временный каталог
#    8 неизвестный тип исходника (не .c/.cc/.cpp/.cxx/.tex)
#   64 ошибка в аргументах командной строки
#  128+N  процесс прерван сигналом N (130 — SIGINT, 143 — SIGTERM, ...)

PROG=${0##*/}
verbose=0
keep=0
tmpdir=

say() {
	[ "$verbose" -eq 1 ] && printf '%s: %s\n' "$PROG" "$*" >&2
	return 0
}

die() {
	code=$1
	shift
	printf '%s: %s\n' "$PROG" "$*" >&2
	exit "$code"
}

usage() {
	printf 'использование: %s [-v] [-k] ИСХОДНЫЙ_ФАЙЛ\n' "$PROG" >&2
	exit 64
}

# --- уборка временного каталога при любом исходе ------------------------------
cleanup() {
	rc=$?
	# сигналы: немедленное прекращение работы, но с уборкой
	trap - EXIT HUP INT TERM QUIT PIPE
	if [ -n "$tmpdir" ] && [ -d "$tmpdir" ]; then
		if [ "$keep" -eq 1 ]; then
			printf '%s: временный каталог сохранён: %s\n' "$PROG" "$tmpdir" >&2
		else
			say "удаляю временный каталог $tmpdir"
			rm -rf -- "$tmpdir"
		fi
		tmpdir=
	fi
	exit "$rc"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 131' QUIT
trap 'exit 141' PIPE

# --- разбор аргументов --------------------------------------------------------
while [ $# -gt 0 ]; do
	case $1 in
	-v | --verbose) verbose=1 ;;
	-k | --keep) keep=1 ;;
	-h | --help) usage ;;
	--) shift; break ;;
	-*) usage ;;
	*) break ;;
	esac
	shift
done

[ $# -eq 1 ] || usage
src=$1

[ -e "$src" ] || die 3 "файл не существует: $src"
[ -f "$src" ] || die 3 "не обычный файл: $src"
[ -r "$src" ] || die 3 "файл не читается: $src"

case $src in
*.c | *.cpp | *.cc | *.cxx | *.tex) ;;
*) die 8 "неизвестный тип исходника: $src (ожидается .c/.cpp/.cc/.cxx/.tex)" ;;
esac

# --- поиск комментария Output: ------------------------------------------------
# Поддерживаются комментарии C/C++ (// / *), shell (#), TeX (%), ini (;), sql (--).
# tr -d '\r' — исходники, сохранённые в Windows с переводами строк CRLF.
out=$(sed -n 's/^[[:space:]]*\(\/\/\|\/\*\|\*\|#\|%\|;\|--\)[[:space:]]*Output:[[:space:]]*\([^[:space:]]*\).*$/\2/p' "$src" | head -n 1 | tr -d '\r')

[ -n "$out" ] || die 4 "в файле $src не найден комментарий вида 'Output: <имя>'"

# имя не должно быть путём и не должно начинаться с дефиса (иначе mv/компилятор
# воспримут его как опцию)
case $out in
'' | . | .. | -* | */* | *\\* | *[!A-Za-z0-9._+-]*)
	die 6 "недопустимое имя конечного файла: '$out'"
	;;
esac
say "конечный файл: $out"

srcdir=$(dirname -- "$src")
srcabs=$(cd -- "$srcdir" && pwd)/$(basename -- "$src")
srcname=${src##*/}

# --- выбор инструмента и временного каталога ----------------------------------
case $src in
*.c) tool=${CC:-cc} ;;
*.cpp | *.cc | *.cxx) tool=${CXX:-c++} ;;
*.tex) tool=${PDFLATEX:-pdflatex} ;;
esac

command -v "$tool" >/dev/null 2>&1 || die 5 "не найден инструмент сборки: $tool"

tmpdir=$(mktemp -d) || { tmpdir=; die 7 "не удалось создать временный каталог (mktemp -d)"; }
say "временный каталог: $tmpdir"

# --- сборка -------------------------------------------------------------------
# Все промежуточные файлы остаются внутри $tmpdir и удаляются вместе с ним.
rc=0
case $src in
*.c | *.cpp | *.cc | *.cxx)
	(
		cd -- "$tmpdir" || exit 1
		[ "$verbose" -eq 1 ] && printf '%s: %s -O2 -Wall -Wextra -o %s %s\n' \
			"$PROG" "$tool" "$out" "$srcabs" >&2
		"$tool" -O2 -Wall -Wextra -o "$out" "$srcabs"
	) || rc=$?
	[ "$rc" -eq 0 ] || die 1 "ошибка компиляции $srcname (код $rc)"
	built=$tmpdir/$out
	;;
*.tex)
	# pdflatex дописывает .pdf, для скрипта имя из Output: — базовое
	base=${out%.pdf}
	(
		cd -- "$tmpdir" || exit 1
		cp -- "$srcabs" ./"$srcname" || exit 1
		# два прохода — для ссылок/оглавления
		"$tool" -interaction=nonstopmode -halt-on-error "$srcname" >/dev/null || exit 1
		"$tool" -interaction=nonstopmode -halt-on-error "$srcname" >/dev/null || exit 1
		[ -f "$base.pdf" ] || cp -- "${srcname%.tex}.pdf" "$base.pdf"
	) || rc=$?
	[ "$rc" -eq 0 ] || die 2 "ошибка сборки TeX $srcname (код $rc)"
	built=$tmpdir/$base.pdf
	out=$base.pdf
	;;
esac

[ -f "$built" ] || die 1 "сборка завершилась без ожидаемого файла: $out"

# --- публикация результата рядом с исходником --------------------------------
mv -f -- "$built" "$srcdir/$out" || die 1 "не удалось записать $srcdir/$out"
say "готово: $srcdir/$out"
exit 0
