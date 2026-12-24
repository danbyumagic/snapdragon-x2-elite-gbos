#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define ASHMEM_NAME_LEN 256
#define __ASHMEMIOC 0x77
#define ASHMEM_GET_NAME      _IOR(__ASHMEMIOC, 2, char[ASHMEM_NAME_LEN])
#define ASHMEM_GET_SIZE      _IO(__ASHMEMIOC, 4)
#define ASHMEM_SET_PROT_MASK _IOW(__ASHMEMIOC, 5, unsigned long)
#define ASHMEM_GET_PROT_MASK _IO(__ASHMEMIOC, 6)
#define ASHMEM_GET_FILE_ID   _IOR(__ASHMEMIOC, 11, unsigned long)

int main(void) {
    int fd = memfd_create("test_bitmap", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (fd < 0) {
        printf("ashmem_test: memfd_create failed: %s\n", strerror(errno));
        return 1;
    }
    if (ftruncate(fd, 65536) < 0) {
        printf("ashmem_test: ftruncate failed: %s\n", strerror(errno));
        return 1;
    }
    long sz = ioctl(fd, ASHMEM_GET_SIZE, 0);
    if (sz != 65536) {
        printf("ashmem_test: ASHMEM_GET_SIZE=%ld errno=%d (%s)\n", sz, errno, strerror(errno));
        return 1;
    }
    char name[ASHMEM_NAME_LEN] = {0};
    if (ioctl(fd, ASHMEM_GET_NAME, name) < 0) {
        printf("ashmem_test: ASHMEM_GET_NAME failed: %s\n", strerror(errno));
        return 1;
    }
    unsigned long fid = 0;
    if (ioctl(fd, ASHMEM_GET_FILE_ID, &fid) < 0) {
        printf("ashmem_test: ASHMEM_GET_FILE_ID failed: %s\n", strerror(errno));
        return 1;
    }
    long prot = ioctl(fd, ASHMEM_GET_PROT_MASK, 0);
    if (prot < 0 || !(prot & PROT_WRITE)) {
        printf("ashmem_test: ASHMEM_GET_PROT_MASK=%ld errno=%d\n", prot, errno);
        return 1;
    }
    if (ioctl(fd, ASHMEM_SET_PROT_MASK, PROT_READ) < 0) {
        printf("ashmem_test: ASHMEM_SET_PROT_MASK(PROT_READ) failed: %s\n", strerror(errno));
        return 1;
    }
    long prot2 = ioctl(fd, ASHMEM_GET_PROT_MASK, 0);
    if (prot2 < 0 || (prot2 & PROT_WRITE)) {
        printf("ashmem_test: expected PROT_WRITE cleared, got %ld\n", prot2);
        return 1;
    }
    printf("ashmem_test: OK size=%ld name=%s fid=%lu prot=%ld->%ld\n", sz, name, fid, prot, prot2);
    close(fd);
    return 0;
}
