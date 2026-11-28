#!/bin/sh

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

cleanup() {
	rc=$?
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

out=$(sed -n 's/^[[:space:]]*\(\/\/\|\/\*\|\*\|#\|%\|;\|--\)[[:space:]]*Output:[[:space:]]*\([^[:space:]]*\).*$/\2/p' "$src" | head -n 1 | tr -d '\r')

[ -n "$out" ] || die 4 "в файле $src не найден комментарий вида 'Output: <имя>'"

case $out in
'' | . | .. | -* | */* | *\\* | *[!A-Za-z0-9._+-]*)
	die 6 "недопустимое имя конечного файла: '$out'"
	;;
esac
say "конечный файл: $out"

srcdir=$(dirname -- "$src")
srcabs=$(cd -- "$srcdir" && pwd)/$(basename -- "$src")
srcname=${src##*/}

case $src in
*.c) tool=${CC:-cc} ;;
*.cpp | *.cc | *.cxx) tool=${CXX:-c++} ;;
*.tex) tool=${PDFLATEX:-pdflatex} ;;
esac

command -v "$tool" >/dev/null 2>&1 || die 5 "не найден инструмент сборки: $tool"

tmpdir=$(mktemp -d) || { tmpdir=; die 7 "не удалось создать временный каталог (mktemp -d)"; }
say "временный каталог: $tmpdir"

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
	base=${out%.pdf}
	(
		cd -- "$tmpdir" || exit 1
		cp -- "$srcabs" ./"$srcname" || exit 1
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

mv -f -- "$built" "$srcdir/$out" || die 1 "не удалось записать $srcdir/$out"
say "готово: $srcdir/$out"
exit 0
