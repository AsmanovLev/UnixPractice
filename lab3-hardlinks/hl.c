/*
 * lab3: жёсткие ссылки — дедупликация файлов по содержимому.
 *
 * Задание: консольное приложение на C/C++ (без вызова внешних приложений),
 * которое обходит указанный каталог, считает для каждого файла хэш,
 * и для файлов с совпадающим хэшем оставляет один экземпляр, а остальные
 * заменяет жёсткими ссылками на оставленный.
 *
 * Использование: hl [-n] [-q] [-v] КАТАЛОГ
 *   -n  только показать, что было бы сделано (dry run)
 *   -q  без сводки
 *   -v  печатать каждую замену и каждый пропуск
 *
 * SHA-1 реализован здесь же (FIPS 180-1), внешние процессы не запускаются.
 * Возврат: 0 — успех, 1 — были ошибки, 2 — ошибка аргументов.
 */

#define _POSIX_C_SOURCE 200809L
#define _FILE_OFFSET_BITS 64

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

/* ------------------------------------------------------------------ SHA-1 */

typedef struct {
	uint32_t h[5];
	uint64_t len; /* в байтах */
	unsigned char buf[64];
	size_t have;
} sha1_ctx;

static uint32_t rol32(uint32_t v, int n) { return (v << n) | (v >> (32 - n)); }

static void sha1_init(sha1_ctx *c)
{
	c->h[0] = 0x67452301u;
	c->h[1] = 0xEFCDAB89u;
	c->h[2] = 0x98BADCFEu;
	c->h[3] = 0x10325476u;
	c->h[4] = 0xC3D2E1F0u;
	c->len = 0;
	c->have = 0;
}

static void sha1_block(sha1_ctx *c, const unsigned char *p)
{
	uint32_t w[80], a, b, d, e, f, k, t, cc;
	int i;

	for (i = 0; i < 16; i++)
		w[i] = ((uint32_t)p[i * 4] << 24) | ((uint32_t)p[i * 4 + 1] << 16) |
		       ((uint32_t)p[i * 4 + 2] << 8) | (uint32_t)p[i * 4 + 3];
	for (i = 16; i < 80; i++)
		w[i] = rol32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);

	a = c->h[0];
	b = c->h[1];
	cc = c->h[2];
	d = c->h[3];
	e = c->h[4];

	for (i = 0; i < 80; i++) {
		if (i < 20) {
			f = (b & cc) | (~b & d);
			k = 0x5A827999u;
		} else if (i < 40) {
			f = b ^ cc ^ d;
			k = 0x6ED9EBA1u;
		} else if (i < 60) {
			f = (b & cc) | (b & d) | (cc & d);
			k = 0x8F1BBCDCu;
		} else {
			f = b ^ cc ^ d;
			k = 0xCA62C1D6u;
		}
		t = rol32(a, 5) + f + e + k + w[i];
		e = d;
		d = cc;
		cc = rol32(b, 30);
		b = a;
		a = t;
	}

	c->h[0] += a;
	c->h[1] += b;
	c->h[2] += cc;
	c->h[3] += d;
	c->h[4] += e;
}

static void sha1_update(sha1_ctx *c, const void *data, size_t n)
{
	const unsigned char *p = data;

	c->len += n;
	while (n > 0) {
		size_t take = 64 - c->have;
		if (take > n)
			take = n;
		memcpy(c->buf + c->have, p, take);
		c->have += take;
		p += take;
		n -= take;
		if (c->have == 64) {
			sha1_block(c, c->buf);
			c->have = 0;
		}
	}
}

static void sha1_final(sha1_ctx *c, unsigned char out[20])
{
	uint64_t bits = c->len * 8;
	unsigned char pad = 0x80;
	int i;

	sha1_update(c, &pad, 1);
	pad = 0;
	while (c->have != 56)
		sha1_update(c, &pad, 1);

	for (i = 7; i >= 0; i--) {
		unsigned char b = (unsigned char)((bits >> (i * 8)) & 0xFF);
		sha1_update(c, &b, 1);
	}
	for (i = 0; i < 5; i++) {
		out[i * 4] = (unsigned char)(c->h[i] >> 24);
		out[i * 4 + 1] = (unsigned char)(c->h[i] >> 16);
		out[i * 4 + 2] = (unsigned char)(c->h[i] >> 8);
		out[i * 4 + 3] = (unsigned char)(c->h[i]);
	}
}

/* --------------------------------------------------------------- утилиты */

static int verbose, quiet, dry;

static void msg(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
}

static void *xmalloc(size_t n)
{
	void *p = malloc(n ? n : 1);
	if (!p) {
		msg("hl: не хватает памяти");
		exit(1);
	}
	return p;
}

static char *xstrdup(const char *s)
{
	size_t n = strlen(s) + 1;
	char *p = xmalloc(n);
	memcpy(p, s, n);
	return p;
}

static char *join(const char *dir, const char *name)
{
	size_t a = strlen(dir), b = strlen(name);
	int slash = (a > 0 && dir[a - 1] != '/');
	char *p = xmalloc(a + (size_t)slash + b + 1);
	memcpy(p, dir, a);
	if (slash)
		p[a++] = '/';
	memcpy(p + a, name, b + 1);
	return p;
}

/* --------------------------------------------------------- список файлов */

typedef struct {
	char *path;
	uint64_t size;
	unsigned char hash[20];
	int hashed;
	dev_t dev;
	ino_t ino;
} entry;

typedef struct {
	entry *v;
	size_t n, cap;
} entries;

static void entries_push(entries *e, entry x)
{
	if (e->n == e->cap) {
		e->cap = e->cap ? e->cap * 2 : 256;
		e->v = realloc(e->v, e->cap * sizeof(*e->v));
		if (!e->v) {
			msg("hl: не хватает памяти");
			exit(1);
		}
	}
	e->v[e->n++] = x;
}

/* рекурсивный обход: собираем только обычные файлы одного устройства */
static int collect(const char *dir, dev_t rootdev, entries *out)
{
	DIR *d = opendir(dir);
	struct dirent *de;
	int errors = 0;

	if (!d) {
		msg("hl: не удалось открыть каталог %s: %s", dir, strerror(errno));
		return 1;
	}

	while ((de = readdir(d)) != NULL) {
		char *path;
		struct stat st;

		if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, ".."))
			continue;

		path = join(dir, de->d_name);
		if (lstat(path, &st) != 0) {
			msg("hl: lstat %s: %s", path, strerror(errno));
			free(path);
			errors++;
			continue;
		}

		if (S_ISDIR(st.st_mode)) {
			errors += collect(path, rootdev, out);
			free(path);
			continue;
		}

		if (!S_ISREG(st.st_mode)) {
			/* симлинки, fifo, сокеты, устройства не трогаем */
			if (verbose)
				msg("  пропуск (не обычный файл): %s", path);
			free(path);
			continue;
		}

		if (st.st_dev != rootdev) {
			/* жёсткая ссылка возможна только в пределах одной ФС */
			msg("hl: пропуск (другая файловая система): %s", path);
			free(path);
			continue;
		}

		entry e = { .path = path, .size = (uint64_t)st.st_size,
			    .dev = st.st_dev, .ino = st.st_ino };
		entries_push(out, e);
	}

	if (closedir(d) != 0) {
		msg("hl: closedir %s: %s", dir, strerror(errno));
		errors++;
	}
	return errors;
}

/* SHA-1 файла; 0 — успех, -1 — ошибка (уже сообщено) */
static int hash_file(entry *e)
{
	unsigned char buf[1 << 16];
	sha1_ctx ctx;
	ssize_t got;
	int fd = open(e->path, O_RDONLY);

	if (fd < 0) {
		msg("hl: не удалось открыть %s: %s", e->path, strerror(errno));
		return -1;
	}

	sha1_init(&ctx);
	while ((got = read(fd, buf, sizeof buf)) > 0)
		sha1_update(&ctx, buf, (size_t)got);
	if (got < 0) {
		msg("hl: ошибка чтения %s: %s", e->path, strerror(errno));
		close(fd);
		return -1;
	}
	if (close(fd) != 0) {
		msg("hl: ошибка закрытия %s: %s", e->path, strerror(errno));
		return -1;
	}

	sha1_final(&ctx, e->hash);
	e->hashed = 1;
	return 0;
}

static int cmp_entry_size_then_path(const void *a, const void *b)
{
	const entry *x = a, *y = b;
	if (x->size < y->size)
		return -1;
	if (x->size > y->size)
		return 1;
	return strcmp(x->path, y->path);
}

static int cmp_entry_hash(const void *a, const void *b)
{
	const entry *x = a, *y = b;
	int c = memcmp(x->hash, y->hash, 20);
	return c ? c : strcmp(x->path, y->path);
}

static void hex(const unsigned char h[20], char out[41])
{
	static const char d[] = "0123456789abcdef";
	int i;
	for (i = 0; i < 20; i++) {
		out[i * 2] = d[h[i] >> 4];
		out[i * 2 + 1] = d[h[i] & 0xF];
	}
	out[40] = 0;
}

/*
 * Заменить файл `victim` жёсткой ссылкой на `keep`.
 * Ссылка создаётся под временным именем в том же каталоге и затем
 * атомарно переименовывается поверх жертвы — так не остаётся окна,
 * в котором файл отсутствует.
 */
static int relink(const char *keep, const char *victim)
{
	char *tmp;
	size_t n = strlen(victim) + 32;
	int rc = 0;

	if (dry) {
		if (verbose)
			msg("  [dry] %s -> %s", victim, keep);
		return 0;
	}

	tmp = xmalloc(n);
	for (unsigned attempt = 0; attempt < 100; attempt++) {
		snprintf(tmp, n, "%s.hl%u.%ld", victim, attempt, (long)getpid());
		if (link(keep, tmp) == 0) {
			if (rename(tmp, victim) != 0) {
				msg("hl: rename %s -> %s: %s", tmp, victim, strerror(errno));
				unlink(tmp);
				rc = -1;
			}
			break;
		}
		if (errno != EEXIST) {
			msg("hl: link %s -> %s: %s", keep, tmp, strerror(errno));
			rc = -1;
			break;
		}
		/* EEXIST — редкая коллизия, пробуем следующее имя */
	}
	free(tmp);
	return rc;
}

static void usage(void)
{
	fprintf(stderr, "использование: hl [-n] [-q] [-v] КАТАЛОГ\n");
	exit(2);
}

int main(int argc, char **argv)
{
	entries all = { 0 };
	struct stat rst;
	char *root;
	int errors = 0;
	size_t i, hashed_files = 0, groups = 0, linked = 0;
	uint64_t saved = 0;
	clock_t t0;

	while (argc > 1 && argv[1][0] == '-' && argv[1][1] != 0) {
		if (!strcmp(argv[1], "-n") || !strcmp(argv[1], "--dry-run"))
			dry = 1;
		else if (!strcmp(argv[1], "-q") || !strcmp(argv[1], "--quiet"))
			quiet = 1;
		else if (!strcmp(argv[1], "-v") || !strcmp(argv[1], "--verbose"))
			verbose = 1;
		else
			usage();
		argc--;
		argv++;
	}
	if (argc != 2)
		usage();

	root = argv[1];
	if (stat(root, &rst) != 0) {
		msg("hl: %s: %s", root, strerror(errno));
		return 1;
	}
	if (!S_ISDIR(rst.st_mode)) {
		msg("hl: %s: не каталог", root);
		return 2;
	}
	/* убираем завершающий '/', чтобы join() не давал двойных слэшей */
	char *r = xstrdup(root);
	size_t rl = strlen(r);
	while (rl > 1 && r[rl - 1] == '/')
		r[--rl] = 0;

	t0 = clock();
	errors += collect(r, rst.st_dev, &all);

	if (all.n == 0) {
		if (!quiet)
			printf("файлов не найдено\n");
		free(r);
		return errors ? 1 : 0;
	}

	/*
	 * Оптимизация: хэшируем только те файлы, у которых размер встречается
	 * больше одного раза, — хэш совпадает только при совпадении размера.
	 */
	qsort(all.v, all.n, sizeof *all.v, cmp_entry_size_then_path);

	size_t run_start = 0;
	while (run_start < all.n) {
		size_t run_end = run_start;
		while (run_end < all.n && all.v[run_end].size == all.v[run_start].size)
			run_end++;
		size_t cnt = run_end - run_start;
		if (cnt > 1) {
			for (i = run_start; i < run_end; i++) {
				if (hash_file(&all.v[i]) != 0) {
					errors++;
					continue;
				}
				hashed_files++;
			}
			qsort(all.v + run_start, cnt, sizeof *all.v, cmp_entry_hash);
		}
		run_start = run_end;
	}

	/* проход по группам одинаковых (размер, хэш) */
	i = 0;
	while (i < all.n) {
		size_t j = i + 1;
		if (!all.v[i].hashed) {
			i++;
			continue;
		}
		while (j < all.n && all.v[j].hashed &&
		       memcmp(all.v[i].hash, all.v[j].hash, 20) == 0)
			j++;
		if (j - i > 1) {
			groups++;
			char hx[41];
			hex(all.v[i].hash, hx);
			if (verbose)
				msg("группа %s (%" PRIu64 " байт, %zu файлов), оставляю %s",
				    hx, all.v[i].size, j - i, all.v[i].path);
			for (size_t k = i + 1; k < j; k++) {
				if (all.v[k].ino == all.v[i].ino && all.v[k].dev == all.v[i].dev)
					continue; /* уже одна и та же ссылка */
				if (relink(all.v[i].path, all.v[k].path) == 0) {
					linked++;
					saved += all.v[i].size;
					if (!quiet && verbose)
						msg("  %s => %s", all.v[k].path, all.v[i].path);
				} else {
					errors++;
				}
			}
		}
		i = j;
	}

	if (!quiet) {
		double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
		printf("%sфайлов просмотрено: %zu\n", dry ? "[dry-run] " : "", all.n);
		printf("%sфайлов с посчитанным хэшем: %zu\n", dry ? "[dry-run] " : "", hashed_files);
		printf("%sгрупп дубликатов: %zu\n", dry ? "[dry-run] " : "", groups);
		printf("%sзаменено жёсткими ссылками: %zu\n", dry ? "[dry-run] " : "", linked);
		printf("%sсэкономлено места: %" PRIu64 " байт (%.2f КиБ)\n",
		       dry ? "[dry-run] " : "", saved, saved / 1024.0);
		printf("время: %.3f с\n", secs);
	}

	for (i = 0; i < all.n; i++)
		free(all.v[i].path);
	free(all.v);
	free(r);

	if (errors)
		msg("hl: завершено с %d ошибками", errors);
	return errors ? 1 : 0;
}
