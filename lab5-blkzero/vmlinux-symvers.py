#!/usr/bin/env python3
"""vmlinux-symvers.py — восстановить Module.symvers из готового vmlinux.

Зачем: внешний модуль ядра, собранный из исходников, не загрузится в ядро с
CONFIG_MODVERSIONS, если CRC экспортируемых символов не совпадают с CRC
работающего ядра. Если конфигурация сборки чуть-чуть отличается от той, которой
собрано работающее ядро, получаем:

    blkzero: disagrees about version of symbol module_layout

Обходной путь: взять CRC непосредственно из самого ядра. В vmlinux таблицы
__ksymtab / __kcrctab хранят по 4 (REL_CRCS) или 8 байт на символ, а имена
лежат в __ksymtab_strings. Символьная таблица (symtab) при этом не нужна —
поэтому скрипт работает и со «сжатым» vmlinux, где .symtab вырезан.

Использование:
    ./scripts/extract-vmlinux /path/to/bzImage > vmlinux
    python3 vmlinux-symvers.py vmlinux > Module.symvers
    make KDIR=<дерево ядра>          # модуль соберётся с CRC работающего ядра
"""

import struct
import sys

SHT_SYMTAB = 2


class Elf:
    def __init__(self, data):
        self.d = data
        if data[:4] != b"\x7fELF":
            raise SystemExit("не ELF-файл")
        if data[4] != 2:
            raise SystemExit("ожидается ELF64")
        self.e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
        self.e_shentsize = struct.unpack_from("<H", data, 0x3A)[0]
        self.e_shnum = struct.unpack_from("<H", data, 0x3C)[0]
        self.e_shstrndx = struct.unpack_from("<H", data, 0x3E)[0]
        self.sections = []
        for i in range(self.e_shnum):
            off = self.e_shoff + i * self.e_shentsize
            name, typ, flags, addr, offset, size, link, info, align, entsize = struct.unpack_from(
                "<IIQQQQIIQQ", data, off
            )
            self.sections.append(
                dict(name_off=name, type=typ, addr=addr, offset=offset, size=size,
                     entsize=entsize, link=link)
            )
        strtab = self.sections[self.e_shstrndx]
        for s in self.sections:
            start = strtab["offset"] + s["name_off"]
            end = data.index(b"\0", start)
            s["name"] = data[start:end].decode("latin1")

    def by_name(self, name):
        for s in self.sections:
            if s["name"] == name:
                return s
        return None

    def vaddr_to_off(self, addr):
        for s in self.sections:
            if s["addr"] and s["addr"] <= addr < s["addr"] + s["size"]:
                return s["offset"] + (addr - s["addr"])
        return None

    def cstr(self, addr):
        off = self.vaddr_to_off(addr)
        if off is None:
            return None
        end = self.d.index(b"\0", off)
        return self.d[off:end].decode("latin1")


def main(path):
    e = Elf(open(path, "rb").read())

    ksym = e.by_name("__ksymtab_strings")
    if not ksym:
        raise SystemExit("нет __ksymtab_strings — это не vmlinux ядра")

    rows = []
    for tab, crc in (("__ksymtab", "__kcrctab"), ("__ksymtab_gpl", "__kcrctab_gpl")):
        t, c = e.by_name(tab), e.by_name(crc)
        if not t or not c:
            continue
        n = t["size"] // 12          # struct kernel_symbol: 3 x s32
        for i in range(n):
            base = t["addr"] + i * 12
            foff = e.vaddr_to_off(base)
            if foff is None:
                continue
            val_off, name_off, _ns_off = struct.unpack_from("<iii", e.d, foff)
            name_addr = base + 4 + name_off       # &ksym->name_offset + name_off
            sym = e.cstr(name_addr)
            if not sym:
                continue
            cslot = c["addr"] + i * 4
            coff = e.vaddr_to_off(cslot)
            if coff is None:
                continue
            raw = struct.unpack_from("<i", e.d, coff)[0]
            # CONFIG_MODULE_REL_CRCS: в таблице лежит смещение от слота до
            # абсолютного символа __crc_<name>, значение которого и есть CRC
            crc_val = (cslot + raw) & 0xFFFFFFFF
            rows.append((crc_val, sym, tab))

    if not rows:
        raise SystemExit("не удалось разобрать таблицы символов")

    seen = set()
    for crc_val, sym, tab in rows:
        if sym in seen:
            continue
        seen.add(sym)
        kind = "EXPORT_SYMBOL_GPL" if tab.endswith("_gpl") else "EXPORT_SYMBOL"
        # формат совпадает с тем, что пишет modpost для vmlinux:
        # crc \t имя \t модуль \t тип экспорта \t пространство имён (пустое)
        print("0x%08x\t%s\tvmlinux\t%s\t" % (crc_val, sym, kind))

    print("восстановлено символов: %d" % len(seen), file=sys.stderr)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__)
        raise SystemExit(2)
    main(sys.argv[1])
