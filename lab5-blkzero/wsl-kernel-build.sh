#!/bin/sh
# wsl-kernel-build.sh — собрать дерево исходников ядра WSL2 с тем же
# LOCALVERSION, что у работающего ядра, чтобы можно было собрать и загрузить
# внешний модуль (lab5).
#
# Запуск (в WSL, от root):
#   sh /mnt/c/Users/User/unixlabs/lab5-blkzero/wsl-kernel-build.sh
#
# Результат: /root/wslk/WSL2-Linux-Kernel-linux-msft-wsl-<версия>, пригодное
# для `make -C <каталог> M=<каталог модуля> modules`.
set -e

VER=${WSL_KERNEL_VER:-6.6.87.2}
TAG="linux-msft-wsl-$VER"
DIR="/root/wslk/WSL2-Linux-Kernel-$TAG"

if [ -f "$DIR/vmlinux" ]; then
	echo "== дерево уже собрано: $DIR"
	echo "$DIR"
	exit 0
fi

mkdir -p /root/wslk
cd /root/wslk

if [ ! -d "$DIR" ]; then
	echo "== скачивание $TAG"
	curl -fL -o wslk.tar.gz "https://github.com/microsoft/WSL2-Linux-Kernel/archive/refs/tags/$TAG.tar.gz"
	echo "== распаковка"
	tar xzf wslk.tar.gz
	rm -f wslk.tar.gz
fi

cd "$DIR"
cp Microsoft/config-wsl .config
echo "== olddefconfig"
make -j8 olddefconfig
echo "== сборка ядра (долго)"
make -j8
echo "== готово"
ls -l vmlinux Module.symvers
echo "$DIR"
