# Практические работы по курсу «ОС UNIX» (М. Пожидаев, ТГУ)

Источник заданий: <https://marigostra.ru/materials/unix.html> — раздел «Практические работы»
(5 работ; в архиве сайта 2020 года было 3, в 2021–2022 — 5, сейчас снова 5).

| # | Работа | Каталог | Стек | Состояние |
|---|--------|---------|------|-----------|
| 1 | Скрипт для сборки | `lab1-build-script/` | POSIX Shell | 21/21 ✓ |
| 2 | Конкурентный контейнер | `lab2-concurrent-container/` | POSIX Shell + podman | 25/25 ✓ (1/10/50 контейнеров) |
| 3 | Жёсткие ссылки | `lab3-hardlinks/` | C (свой SHA-1) | 18/18 ✓ |
| 4 | Горизонтально масштабируемый сервис | `lab4-microservice/` | Go + compose + брокер + LB | 19/19 ✓ `tests.py` |
| 5 | Имитатор `/dev/zero` | `lab5-blkzero/` | модуль ядра (blk-mq) | собирается ✓, загрузка в WSL блокирована ядром |

## Что где запускать

```sh
# 1
sh lab1-build-script/tests.sh

# 3
make -C lab3-hardlinks && sh lab3-hardlinks/tests.sh

# 2 (нужен podman или docker; --local-only — без контейнеров)
sh lab2-concurrent-container/tests.sh --local-only
sh lab2-concurrent-container/tests.sh

# 4 (нужны podman/docker + compose + python3)
./lab4-microservice/run.sh 5
python3 lab4-microservice/tests.py --scale=5

# 5 (нужны заголовки ядра)
make -C lab5-blkzero
```

## Похожие публичные репозитории (найдено для сверки подходов)

Студенты ТГУ складывают лабы по шаблону `<группа>.<курс>.<фамилия>.labN`.
Полного набора из 5 работ в паблике нет; самое близкое:

| Репозиторий | Что есть |
|-------------|----------|
| `Mor193/unix-os-labs` | lab1 (build.sh), lab2 (Dockerfile + worker.sh), lab3 (дедуп C++/OpenSSL), lab4 (compose: Redis + controller + worker×3) |
| `naile-dsc/932404.UNIX.mamedov.lab1`, `gundalini/932404.UNIX.viongradov.lab1` | только лаба 1 |
| `FarzadAF292/unix-lab1-build-script`, `FarzadAF292/unix-lab2-concurrent-container` | лабы 1–2 (по репозиторию на лабу) |
| `Mor193/932402.unix.lab1`, `Mor193/932402.unix.lab2` | лабы 1–2 |
| `galaxyginiti/unix_lab1`, `galaxyginiti/concurrent-container`, `DashkaCherapashka/unix_laba2`, `ReGo2552/os_unix.lab1`, `hikaru-kl/unix.filonenko.lab1`, `OleksLukin/932004.Lukin.UNIX.Lab1` | лабы 1–2 |
| `StrayDeR28/Operation_Systems_labs` | модули ядра, но не `/dev/zero` (procfs) |

Лаба 5 (имитатор `/dev/zero`) в паблике отсутствует — публичных реализаций не нашлось.
Из чужих решений взяты только идеи: срезание `\r` при разборе `Output:` (CRLF-исходники)
и лимиты ресурсов в compose для lab4.

## Окружение, в котором всё проверялось

* Void Linux в WSL2 (kernel 6.6.87.2-microsoft-standard-WSL2), podman 5.8.2 + podman-compose;
* GCC 14.2.1, Go 1.26.1, GNU awk/mawk, coreutils;
* LaTeX не установлен, поэтому ветка сборки `.tex` в lab1 проверена только по
  диагностике (код 5 «нет компилятора»); при наличии `pdflatex` она работает тем же
  механизмом (см. `bs.sh`, ветка `*.tex`).

## Побочно исправлено в окружении

`node`/`pi` в WSL падали с `undefined symbol: uv_tcp_keepalive_ex`: `nodejs-24.22.1_1`
был собран против libuv ≥ 1.52, а установлен был `libuv-1.51.0_1` (половинчатое
обновление). Лечение: `sudo xbps-install -Sy libuv`. После этого `node -v` и
`pi --version` работают. В системе остаётся ~390 неустановленных обновлений —
`sudo xbps-install -Su` по желанию.
