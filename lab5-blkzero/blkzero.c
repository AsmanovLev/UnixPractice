// blkzero — блочное устройство, имитирующее /dev/zero.
//
// Требование: модуль ядра Linux, обслуживающий блочное устройство, которое
// поддерживает только чтение и забивает весь предоставленный буфер нулями.
// Запросы на запись отвергаются (BLK_STS_IOERR).
//
// Устройство регистрируется через blk-mq (многоочередной блочный слой),
// размер задаётся параметром модуля size_mb (по умолчанию 8 МиБ).
//
// Сборка и проверка — см. README.md и Makefile.

#include <linux/blk-mq.h>
#include <linux/blkdev.h>
#include <linux/highmem.h>
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/version.h>

#define DRV_NAME "blkzero"
#define DEV_NAME "zerozero"

static int size_mb = 8;
module_param(size_mb, int, 0444);
MODULE_PARM_DESC(size_mb, "размер устройства в МиБ (по умолчанию 8)");

static struct blk_mq_tag_set bz_tag_set;
static struct gendisk *bz_disk;

/*
 * Обработчик очереди: единственное, что мы умеем, — зануление буферов
 * запросов на чтение. Запись не поддерживается.
 */
static blk_status_t bz_queue_rq(struct blk_mq_hw_ctx *hctx,
				const struct blk_mq_queue_data *bd)
{
	struct request *rq = bd->rq;
	blk_status_t st = BLK_STS_OK;

	blk_mq_start_request(rq);

	if (op_is_write(req_op(rq))) {
		/* устройство только для чтения */
		blk_mq_end_request(rq, BLK_STS_IOERR);
		return BLK_STS_OK;
	}

	/* чтение: заполняем все сегменты запроса нулями */
	{
		struct req_iterator iter;
		struct bio_vec bvec;

		rq_for_each_segment(bvec, rq, iter) {
			char *p = kmap_local_page(bvec.bv_page);

			if (!p) {
				blk_mq_end_request(rq, BLK_STS_RESOURCE);
				return BLK_STS_OK;
			}
			memset(p + bvec.bv_offset, 0, bvec.bv_len);
			kunmap_local(p);
		}
	}

	blk_mq_end_request(rq, st);
	return BLK_STS_OK;
}

static const struct blk_mq_ops bz_mq_ops = {
	.queue_rq = bz_queue_rq,
};

static const struct block_device_operations bz_fops = {
	.owner = THIS_MODULE,
};

static int __init bz_init(void)
{
	int ret;

	if (size_mb <= 0 || size_mb > 1024) {
		pr_err(DRV_NAME ": недопустимый size_mb=%d (1..1024)\n", size_mb);
		return -EINVAL;
	}

	memset(&bz_tag_set, 0, sizeof(bz_tag_set));
	bz_tag_set.ops = &bz_mq_ops;
	bz_tag_set.nr_hw_queues = 1;   /* синхронное обслуживание: одной очереди достаточно */
	bz_tag_set.queue_depth = 128;
	bz_tag_set.numa_node = NUMA_NO_NODE;
	bz_tag_set.flags = BLK_MQ_F_SHOULD_MERGE;
	bz_tag_set.cmd_size = 0;

	ret = blk_mq_alloc_tag_set(&bz_tag_set);
	if (ret) {
		pr_err(DRV_NAME ": blk_mq_alloc_tag_set: %d\n", ret);
		return ret;
	}

#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 9, 0)
	/* в 6.9+ первым аргументом идут ограничения очереди */
	{
		struct queue_limits lim = {
			.logical_block_size = 512,
			.physical_block_size = 512,
			.io_min = 512,
			.max_hw_sectors = 128,
		};
		bz_disk = blk_mq_alloc_disk(&lim, &bz_tag_set, NULL);
	}
#else
	bz_disk = blk_mq_alloc_disk(&bz_tag_set, NULL);
#endif

	if (IS_ERR(bz_disk)) {
		ret = PTR_ERR(bz_disk);
		pr_err(DRV_NAME ": blk_mq_alloc_disk: %d\n", ret);
		blk_mq_free_tag_set(&bz_tag_set);
		return ret;
	}

	bz_disk->fops = &bz_fops;
	bz_disk->private_data = NULL;

	ret = snprintf(bz_disk->disk_name, DISK_NAME_LEN, "%s", DEV_NAME);
	if (ret <= 0 || ret >= DISK_NAME_LEN) {
		ret = -EINVAL;
		goto put_disk;
	}

	/* размер: size_mb МиБ по 512-байтных секторов */
	set_capacity(bz_disk, (sector_t)size_mb * 1024 * 1024 / 512);

	ret = add_disk(bz_disk);
	if (ret) {
		pr_err(DRV_NAME ": add_disk: %d\n", ret);
		goto put_disk;
	}

	pr_info(DRV_NAME ": /dev/%s готов, %d МиБ, только чтение\n", DEV_NAME, size_mb);
	return 0;

put_disk:
	put_disk(bz_disk);
	bz_disk = NULL;
	blk_mq_free_tag_set(&bz_tag_set);
	return ret;
}

static void __exit bz_exit(void)
{
	if (bz_disk) {
		del_gendisk(bz_disk);
		put_disk(bz_disk);
		bz_disk = NULL;
	}
	blk_mq_free_tag_set(&bz_tag_set);
	pr_info(DRV_NAME ": выгружен\n");
}

module_init(bz_init);
module_exit(bz_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("лабораторная работа по курсу ОС UNIX");
MODULE_DESCRIPTION("Блочное устройство, читающее нули (имитатор /dev/zero)");
MODULE_VERSION("1.0");
