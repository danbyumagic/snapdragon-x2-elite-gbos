/* partresize.c — inform the Linux kernel of a resized GPT partition via BLKPG_RESIZE_PARTITION.
 * Works even when sibling partitions on the same disk (e.g. GBOS_ESP, GBOS_SUPER) are mounted.
 * Usage: partresize <disk_dev> <part_num> <start_bytes> <length_bytes>
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/blkpg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "usage: %s <disk> <pno> <start_bytes> <length_bytes>\n", argv[0]);
        return 2;
    }
    const char *disk = argv[1];
    int pno = atoi(argv[2]);
    long long start = strtoll(argv[3], NULL, 10);
    long long length = strtoll(argv[4], NULL, 10);
    if (pno <= 0 || start < 0 || length <= 0) {
        fprintf(stderr, "invalid args\n");
        return 2;
    }
    int fd = open(disk, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        fprintf(stderr, "open(%s): %s\n", disk, strerror(errno));
        return 1;
    }
    struct blkpg_partition part;
    memset(&part, 0, sizeof(part));
    part.pno = pno;
    part.start = start;
    part.length = length;

    struct blkpg_ioctl_arg arg;
    memset(&arg, 0, sizeof(arg));
    arg.op = BLKPG_RESIZE_PARTITION;
    arg.datalen = sizeof(part);
    arg.data = &part;

    if (ioctl(fd, BLKPG, &arg) < 0) {
        fprintf(stderr, "ioctl(BLKPG_RESIZE_PARTITION, %s p%d): %s\n", disk, pno, strerror(errno));
        close(fd);
        return 1;
    }
    close(fd);
    return 0;
}
