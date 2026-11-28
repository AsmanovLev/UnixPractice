#!/bin/sh
# tests.sh — самопроверка программы hl (жёсткие ссылки).
set -u

here=$(cd -- "$(dirname -- "$0")" && pwd)
HL=$here/hl
fails=0
total=0

ok() { total=$((total + 1)); printf 'ok   %s\n' "$1"; }
bad() { total=$((total + 1)); fails=$((fails + 1)); printf 'FAIL %s\n' "$1"; }

check() { # описание, ожидание, факт
	if [ "$2" = "$3" ]; then ok "$1 ($3)"; else bad "$1: ожидалось '$2', получено '$3'"; fi
}

[ -x "$HL" ] || { echo "сначала make: нет $HL" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT HUP INT TERM

# ---------------------------------------------------------------- сценарий 1
d=$work/t1
mkdir -p "$d/sub" "$d/other"
printf 'identical payload\n' > "$d/a.txt"
printf 'identical payload\n' > "$d/b.txt"
printf 'identical payload\n' > "$d/sub/c.txt"
printf 'different payload\n' > "$d/other/d.txt"

"$HL" -q "$d"
check "код возврата" 0 $?

inode_a=$(ls -i "$d/a.txt" | awk '{print $1}')
inode_b=$(ls -i "$d/b.txt" | awk '{print $1}')
inode_c=$(ls -i "$d/sub/c.txt" | awk '{print $1}')
inode_d=$(ls -i "$d/other/d.txt" | awk '{print $1}')

check "a и b — один inode" "$inode_a" "$inode_b"
check "a и c — один inode" "$inode_a" "$inode_c"
if [ "$inode_a" != "$inode_d" ]; then ok "уникальный файл не тронут"; else bad "уникальный файл получил тот же inode"; fi
check "содержимое сохранилось" "identical payload" "$(cat "$d/b.txt")"
check "nlink == 3" 3 "$(stat -c %h "$d/a.txt")"

# ---------------------------------------------------------------- валидация
bad_count=0
for f in "$d/a.txt" "$d/b.txt" "$d/sub/c.txt"; do
	printf 'identical payload\n' | cmp -s - "$f" || bad_count=$((bad_count + 1))
done
check "все копии побайтово равны исходным" 0 "$bad_count"

# ------------------------------------------------------------- идемпотентность
out=$("$HL" "$d")
links=$(printf '%s' "$out" | sed -n 's/заменено жёсткими ссылками: //p')
check "повторный запуск ничего не меняет" 0 "$links"

# ------------------------------------------------------------------- dry-run
d2=$work/t2
mkdir -p "$d2"
printf 'x\n' > "$d2/1"
printf 'x\n' > "$d2/2"
"$HL" -n -q "$d2"
i1=$(ls -i "$d2/1" | awk '{print $1}')
i2=$(ls -i "$d2/2" | awk '{print $1}')
if [ "$i1" != "$i2" ]; then ok "dry-run не изменил файлы"; else bad "dry-run всё-таки склеил файлы"; fi

# ---------------------------------------------------------- пустые файлы
d3=$work/t3
mkdir -p "$d3"
: > "$d3/e1"
: > "$d3/e2"
: > "$d3/e3"
"$HL" -q "$d3"
check "три пустых файла склеены (nlink 3)" 3 "$(stat -c %h "$d3/e1")"

# ---------------------------------------------------------------- симлинки
d4=$work/t4
mkdir -p "$d4"
printf 'data\n' > "$d4/real"
printf 'data\n' > "$d4/dup"
ln -s real "$d4/link"
"$HL" -q "$d4"
if [ -L "$d4/link" ]; then ok "симлинк не тронут"; else bad "симлинк превратился в файл"; fi
check "дубликат склеен" "$(stat -c %i "$d4/real")" "$(stat -c %i "$d4/dup")"

# ------------------------------------------------ ошибки аргументов и путь
"$HL" >/dev/null 2>&1
check "без аргументов — код 2" 2 $?
"$HL" /nonexistent/dir >/dev/null 2>&1
check "несуществующий каталог — код 1" 1 $?
"$HL" "$d4/real" >/dev/null 2>&1
check "аргумент-файл — код 2" 2 $?

# --------------------------------------- без вызова внешних приложений
if command -v strace >/dev/null 2>&1; then
	d5=$work/t5
	mkdir -p "$d5"
	printf 'z\n' > "$d5/f1"
	printf 'z\n' > "$d5/f2"
	execs=$(strace -f -e trace=execve -o "$work/strace.log" "$HL" -q "$d5" >/dev/null 2>&1; grep -c execve "$work/strace.log")
	# допустим только один execve — сам процесс hl
	check "внешние программы не запускаются (execve)" 1 "$execs"
else
	ok "strace отсутствует — проверка на execve пропущена"
fi

# ------------------------------------------------------ масштаб (200 файлов)
d6=$work/t6
mkdir -p "$d6"
i=0
while [ $i -lt 200 ]; do
	printf 'block %d\n' $((i % 20)) > "$d6/f$i"
	i=$((i + 1))
done
"$HL" -q "$d6"
uniq_inodes=$(find "$d6" -type f -exec stat -c %i {} + | sort -u | wc -l)
check "уникальных inode ровно 20" 20 "$uniq_inodes"
check "nlink у оставленного файла 10" 10 "$(stat -c %h "$d6/f0")"

echo
printf 'итого: %d, провалов: %d\n' "$total" "$fails"
[ "$fails" -eq 0 ]
