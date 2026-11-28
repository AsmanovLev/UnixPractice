CC ?= cc
CFLAGS ?= -O2 -std=c11 -Wall -Wextra -Wpedantic
LDFLAGS ?=

all: hl

hl: hl.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

test: hl
	sh tests.sh

bench: hl
	@echo "== бенчмарк на 2000 файлов с дубликатами"
	@rm -rf /tmp/hl-bench && mkdir -p /tmp/hl-bench
	@i=0; while [ $$i -lt 2000 ]; do printf 'content number %d\n' $$((i % 200)) > /tmp/hl-bench/f$$i.txt; i=$$((i+1)); done
	@./hl /tmp/hl-bench
	@echo "== повторный запуск (должен быть 0 замен)"
	@./hl /tmp/hl-bench

clean:
	rm -f hl
	rm -rf /tmp/hl-bench

.PHONY: all test bench clean
