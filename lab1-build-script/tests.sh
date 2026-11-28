#!/bin/sh
# tests.sh — самопроверка скрипта bs.sh.
# Запуск: sh tests.sh   (из любого каталога)
# Возвращает 0, если все проверки прошли.

here=$(cd -- "$(dirname -- "$0")" && pwd)
BS=$here/bs.sh
EX=$here/examples
fails=0
total=0

work=$(mktemp -d) || exit 1
trap 'rm -rf -- "$work"' EXIT HUP INT TERM

# изолированный TMPDIR нужен, чтобы проверять уборку временных каталогов
TMPROOT=$work/tmp
mkdir -p "$TMPROOT"
export TMPDIR=$TMPROOT

ok() {
	total=$((total + 1))
	printf 'ok   %s\n' "$1"
}

bad() {
	total=$((total + 1))
	fails=$((fails + 1))
	printf 'FAIL %s\n' "$1"
}

# ожидаемый код возврата + (опционально) наличие файла
expect() {
	desc=$1 want=$2 got=$3
	if [ "$want" = "$got" ]; then
		ok "$desc (код $got)"
	else
		bad "$desc: ожидался код $want, получен $got"
	fi
}

# рабочая копия примеров, чтобы мусор не оставался в дереве репозитория
cp -R "$EX" "$work/src" || exit 1

echo "== обычная сборка C"
sh "$BS" "$work/src/hello.c"
expect "hello.c собран" 0 $?
if [ -x "$work/src/hello" ]; then
	ok "рядом с исходником появился исполняемый hello"
	[ "$("$work/src/hello")" = "hello from lab1" ] && ok "hello запускается и печатает ожидаемое" || bad "hello печатает не то"
else
	bad "файл hello не появился рядом с исходником"
fi

echo "== сборка C++"
if command -v "${CXX:-c++}" >/dev/null 2>&1; then
	sh "$BS" "$work/src/hello.cpp"
	expect "hello.cpp собран" 0 $?
	[ -x "$work/src/hello-cpp" ] && ok "появился hello-cpp" || bad "нет hello-cpp"
else
	ok "C++ компилятор отсутствует — проверка пропущена"
fi

echo "== временные каталоги убраны"
left=$(find "$TMPROOT" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
[ "$left" = 0 ] && ok "в TMPDIR не осталось каталогов" || bad "в TMPDIR осталось $left каталогов"

echo "== CRLF-исходник (как из Windows)"
printf '// Output: hello-crlf\r\n#include <stdio.h>\r\nint main(void){return 0;}\r\n' > "$work/src/hello-crlf.c"
sh "$BS" "$work/src/hello-crlf.c" >/dev/null 2>&1
expect "CRLF-исходник собран" 0 $?
[ -x "$work/src/hello-crlf" ] && ok "имя из Output: разобрано без CR" || bad "файл hello-crlf не создан"

echo "== ошибки"
sh "$BS" "$work/src/broken.c" 2>/dev/null
expect "синтаксическая ошибка" 1 $?

sh "$BS" "$work/src/no-output.c" 2>/dev/null
expect "нет комментария Output:" 4 $?

sh "$BS" "$work/src/bad-output-name.c" 2>/dev/null
expect "недопустимое имя в Output:" 6 $?

sh "$BS" "$work/src/absent.c" 2>/dev/null
expect "несуществующий файл" 3 $?

sh "$BS" >/dev/null 2>&1
expect "нет аргументов" 64 $?

sh "$BS" -x "$work/src/hello.c" >/dev/null 2>&1
expect "неизвестный флаг" 64 $?

printf '// Output: x\nint main(void){return 0;}\n' > "$work/src/weird.txt"
sh "$BS" "$work/src/weird.txt" >/dev/null 2>&1
expect "неизвестное расширение (.txt с Output:)" 8 $?



echo "== отсутствие компилятора"
CC=/nonexistent/cc sh "$BS" "$work/src/hello.c" >/dev/null 2>&1
expect "CC не найден" 5 $?

echo "== временный каталог убирается при ошибке компиляции"
sh "$BS" "$work/src/broken.c" >/dev/null 2>&1
left=$(find "$TMPROOT" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
[ "$left" = 0 ] && ok "после ошибки TMPDIR чист" || bad "после ошибки осталось $left каталогов"

echo "== сборка TeX (если есть pdflatex)"
if command -v "${PDFLATEX:-pdflatex}" >/dev/null 2>&1; then
	sh "$BS" "$work/src/doc.tex" >/dev/null
	expect "doc.tex собран" 0 $?
	[ -f "$work/src/doc.pdf" ] && ok "doc.pdf появился" || bad "нет doc.pdf"
else
	# без TeX проверяем хотя бы диагностику отсутствия инструмента
	PDFLATEX=/nonexistent/pdflatex sh "$BS" "$work/src/doc.tex" >/dev/null 2>&1
	expect "pdflatex отсутствует — код 5" 5 $?
fi

echo "== уборка при сигнале"
# фальшивый компилятор: спит, чтобы успеть послать сигнал
cat > "$work/fakecc" <<'EOF'
#!/bin/sh
sleep 30
exit 0
EOF
chmod +x "$work/fakecc"
CC=$work/fakecc sh "$BS" "$work/src/hello.c" 2>/dev/null &
pid=$!
sleep 1
kill -TERM "$pid" 2>/dev/null
wait "$pid"
rc=$?
expect "прерывание по SIGTERM" 143 $rc
left=$(find "$TMPROOT" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
[ "$left" = 0 ] && ok "после SIGTERM временный каталог удалён" || bad "после SIGTERM осталось $left каталогов"
pkill -f "$work/fakecc" 2>/dev/null

echo "== ключ -k сохраняет каталог"
CC=$work/fakecc sh "$BS" -k "$work/src/hello.c" >/dev/null 2>&1 &
pid=$!
sleep 1
kill -TERM "$pid" 2>/dev/null
wait "$pid" 2>/dev/null
left=$(find "$TMPROOT" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
[ "$left" -ge 1 ] && ok "с -k каталог сохранён (для отладки)" || bad "с -k каталог тоже удалён"
pkill -f "$work/fakecc" 2>/dev/null
rm -rf -- "$TMPROOT"/*

echo
printf 'итого: %d, провалов: %d\n' "$total" "$fails"
[ "$fails" -eq 0 ]
