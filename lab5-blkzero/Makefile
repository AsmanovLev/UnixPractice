# Модуль ядра: имитатор /dev/zero (только чтение, забивает буфер нулями).
#
# Обычная сборка против заголовков текущего ядра:
#     make
#
# Сборка против конкретного дерева ядра (например, исходников WSL2):
#     make KDIR=/root/wslk/WSL2-Linux-Kernel-linux-msft-wsl-6.6.87.2

obj-m := blkzero.o

KDIR ?= /lib/modules/$(shell uname -r)/build
PWD := $(shell pwd)

all:
	@test -d $(KDIR) || { echo "нет заголовков ядра: $(KDIR)"; echo "укажите KDIR=... "; exit 1; }
	$(MAKE) -C $(KDIR) M=$(PWD) modules

clean:
	@test -d $(KDIR) && $(MAKE) -C $(KDIR) M=$(PWD) clean 2>/dev/null || rm -f *.o *.ko *.mod *.mod.c modules.order Module.symvers

install: all
	insmod ./blkzero.ko size_mb=8

uninstall:
	-rmmod blkzero

# проверка поведения устройства (нужны права root)
check: install
	@echo "== размер устройства"
	blockdev --getsize64 /dev/zerozero
	@echo "== чтение 1 МиБ: все байты должны быть нулями"
	dd if=/dev/zerozero of=/tmp/bz.bin bs=1M count=1 status=none
	@cmp -s /tmp/bz.bin /dev/zero && echo "ok: содержимое — нули" || echo "FAIL: не нули"
	@echo "== запись должна быть отвергнута"
	@dd if=/dev/zero of=/dev/zerozero bs=512 count=1 status=none 2>&1 | sed 's/^/   /' ; \
		echo "   (ожидается ошибка ввода-вывода)"
	@rm -f /tmp/bz.bin

.PHONY: all clean install uninstall check
