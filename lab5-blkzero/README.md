# Лабораторная работа 5. Имитатор `/dev/zero`

Требование: модуль ядра Linux, обслуживающий блочное устройство, аналогичное по
функциям `/dev/zero`: устройство поддерживает **только чтение** и забивает весь
предоставленный буфер нулями. Допускается синхронный или асинхронный режим
(для такой работы асинхронный не обязателен).

## Реализация

`blkzero.c` регистрирует блочное устройство через **blk-mq** (современный
многоочередной блочный слой ядра):

* `blk_mq_tag_set` с одной аппаратной очередью и глубиной 128 — для устройства,
  которое не делает ввода-вывода, этого достаточно;
* `blk_mq_alloc_disk()` + `add_disk()` — регистрация диска `/dev/zerozero`;
* `.queue_rq`: для запросов чтения идём по сегментам (`rq_for_each_segment`) и
  зануляем каждый буфер через `kmap_local_page()`/`memset()`/`kunmap_local()`;
  запросы на запись отвергаются кодом `BLK_STS_IOERR` — устройство только для чтения;
* размер задаётся параметром модуля: `insmod blkzero.ko size_mb=8` (1..1024 МиБ);
* никакого собственного хранилища нет, данные не выделяются: чтение — это `memset`.

Поддерживаются два API: `blk_mq_alloc_disk(set, data)` для ядер < 6.9 и
`blk_mq_alloc_disk(lim, set, data)` для 6.9+ (см. `#if LINUX_VERSION_CODE`).

## Проверено на практике (WSL2, Void Linux)

Сборка прошла полностью:

```
$ make KDIR=/root/wslk/WSL2-Linux-Kernel-linux-msft-wsl-6.6.87.2
  CC [M]  blkzero.o
  MODPOST /root/blkzero-build/Module.symvers
  CC [M]  blkzero.mod.o
  LD [M]  blkzero.ko            # 299 888 байт, без предупреждений modpost
```

Загрузить модуль в **штатное** ядро WSL2 не удалось — и это ограничение среды, а не кода:

1. `blkzero: disagrees about version of symbol module_layout` — ядро WSL собрано
   с другими CRC (`CONFIG_MODVERSIONS=y`), чем даёт сборка из опубликованного
   `Microsoft/config-wsl` (наш CRC `0x371d14fe`, у работающего ядра `0x3340067f`).
2. Обход: CRC можно вытащить прямо из образа ядра — `vmlinux-symvers.py`
   разбирает `__ksymtab/__kcrctab` (`CONFIG_MODULE_REL_CRCS`) и восстанавливает
   12 752 экспортируемых символа вместе с CRC. С таким `Module.symvers` модуль
   собирается без единого `undefined`.
3. После этого остаётся `Invalid relocation target, existing value is nonzero for
   type 1` — та же ошибка воспроизводится на пустом hello-world модуле, т.е.
   дело в несовпадении конфигурации (IBT/RETHUNK/CALL_DEPTH_TRACKING), а не в коде.

Вывод: чтобы загрузить модуль в WSL, надо собрать и загрузить собственное ядро
(`wsl-kernel-build.sh` + `wsl --kernel`). На обычном дистрибутивном ядре
(`make` с `/lib/modules/$(uname -r)/build`) загрузка штатная.

## Состав

| Файл | Назначение |
|------|-----------|
| `blkzero.c` | модуль ядра |
| `Makefile` | сборка, установка, `make check` (проверка поведения устройства) |
| `wsl-kernel-build.sh` | сборка дерева исходников ядра WSL2 (чтобы можно было собрать модуль с точным `vermagic`) |
| `vmlinux-symvers.py` | восстановление `Module.symvers` (CRC) из готового `vmlinux`/bzImage |

## Сборка

Против обычного дистрибутивного ядра:

```sh
sudo xbps-install -S linux6.12 linux6.12-headers   # заголовки своего ядра
make                    # -> blkzero.ko
sudo make install       # insmod ./blkzero.ko size_mb=8
sudo make check         # размер, чтение нулей, отказ записи
sudo make uninstall
```

В WSL2 у работающего ядра нет заголовков, поэтому дерево исходников собирается
скриптом (тэг должен совпадать с `uname -r`):

```sh
sudo sh wsl-kernel-build.sh                     # ~1.5 ГБ, сборка ядра
make KDIR=/root/wslk/WSL2-Linux-Kernel-linux-msft-wsl-6.6.87.2
sudo insmod ./blkzero.ko size_mb=8
```

## Ожидаемое поведение

```
# blockdev --getsize64 /dev/zerozero
8388608
# dd if=/dev/zerozero of=/tmp/x bs=1M count=1 status=none && cmp /tmp/x /dev/zero && echo ok
ok
# dd if=/dev/zero of=/dev/zerozero bs=512 count=1
dd: error writing '/dev/zerozero': Input/output error
# mkfs.ext4 /dev/zerozero        # тоже не получится: запись запрещена
```
