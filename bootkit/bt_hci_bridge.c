/*
 * bt_hci_bridge.c — Minimal static H4 PTY <-> Linux HCI_CHANNEL_USER bridge.
 *
 * Bridges raw Bluetooth H4 UART framing on /dev/gbos_bt (symlink to a PTY)
 * directly to a Linux BlueZ controller socket (hci0, HCI_CHANNEL_USER),
 * bypassing the Linux host stack so Android's
 * android.hardware.bluetooth-service.cuttlefish --serial /dev/gbos_bt
 * gets exclusive raw access (including LE commands even if CONFIG_BT_LE=n).
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>

#ifndef AF_BLUETOOTH
#define AF_BLUETOOTH 31
#endif
#ifndef BTPROTO_HCI
#define BTPROTO_HCI 1
#endif
#ifndef HCI_CHANNEL_RAW
#define HCI_CHANNEL_RAW 0
#endif
#ifndef HCI_CHANNEL_USER
#define HCI_CHANNEL_USER 1
#endif
#ifndef HCIDEVDOWN
#define HCIDEVDOWN _IOW('H', 202, int)
#endif

struct gbos_sockaddr_hci {
    sa_family_t hci_family;
    unsigned short hci_dev;
    unsigned short hci_channel;
};

#define H4_CMD 0x01
#define H4_ACL 0x02
#define H4_SCO 0x03
#define H4_EVT 0x04
#define H4_ISO 0x05

#define PKT_BUF_SIZE 65544
#define LINK_PATH "/dev/gbos_bt"

static int write_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n > 0) {
            off += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return -1;
        }
    }
    return 0;
}

static size_t h4_expected_len(const uint8_t *buf, size_t have) {
    if (have < 1)
        return 0;
    switch (buf[0]) {
    case H4_CMD:
        if (have < 4) return 0;
        return 4u + buf[3];
    case H4_ACL:
        if (have < 5) return 0;
        return 5u + ((size_t)buf[3] | ((size_t)buf[4] << 8));
    case H4_SCO:
        if (have < 4) return 0;
        return 4u + buf[3];
    case H4_ISO:
        if (have < 5) return 0;
        return 5u + (((size_t)buf[3] | ((size_t)buf[4] << 8)) & 0x3fffu);
    default:
        return (size_t)-1; /* invalid H4 packet type */
    }
}

static int open_hci_user(int dev_idx) {
    char sysfs[64];
    snprintf(sysfs, sizeof(sysfs), "/sys/class/bluetooth/hci%d", dev_idx);

    for (int attempt = 0; attempt < 60; attempt++) {
        if (access(sysfs, F_OK) != 0) {
            usleep(500000);
            continue;
        }
        /* Ensure controller is DOWN before binding HCI_CHANNEL_USER */
        int raw = socket(AF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
        if (raw >= 0) {
            (void)ioctl(raw, HCIDEVDOWN, dev_idx);
            close(raw);
        }

        int fd = socket(AF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
        if (fd < 0) {
            fprintf(stderr, "bt_hci_bridge: socket(AF_BLUETOOTH): %s\n", strerror(errno));
            usleep(500000);
            continue;
        }
        struct gbos_sockaddr_hci addr;
        memset(&addr, 0, sizeof(addr));
        addr.hci_family = AF_BLUETOOTH;
        addr.hci_dev = (unsigned short)dev_idx;
        addr.hci_channel = HCI_CHANNEL_USER;

        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
            fprintf(stderr, "bt_hci_bridge: bound hci%d on HCI_CHANNEL_USER (fd=%d)\n", dev_idx, fd);
            return fd;
        }
        fprintf(stderr, "bt_hci_bridge: bind hci%d failed (attempt %d): %s\n",
                dev_idx, attempt + 1, strerror(errno));
        close(fd);
        usleep(500000);
    }
    return -1;
}

static int open_pty_link(const char *link_path) {
    int ptm = open("/dev/ptmx", O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (ptm < 0) {
        fprintf(stderr, "bt_hci_bridge: open(/dev/ptmx): %s\n", strerror(errno));
        return -1;
    }
    int pty_num = -1;
    if (ioctl(ptm, TIOCGPTN, &pty_num) < 0) {
        fprintf(stderr, "bt_hci_bridge: TIOCGPTN: %s\n", strerror(errno));
        close(ptm);
        return -1;
    }
    int unlock = 0;
    if (ioctl(ptm, TIOCSPTLCK, &unlock) < 0) {
        fprintf(stderr, "bt_hci_bridge: TIOCSPTLCK: %s\n", strerror(errno));
        close(ptm);
        return -1;
    }
    struct termios tio;
    if (tcgetattr(ptm, &tio) == 0) {
        cfmakeraw(&tio);
        cfsetispeed(&tio, B115200);
        cfsetospeed(&tio, B115200);
        (void)tcsetattr(ptm, TCSANOW, &tio);
    }
    char pts_path[64];
    snprintf(pts_path, sizeof(pts_path), "/dev/pts/%d", pty_num);
    if (chmod(pts_path, 0666) < 0) {
        fprintf(stderr, "bt_hci_bridge: chmod(%s): %s\n", pts_path, strerror(errno));
    }
    unlink(link_path);
    if (symlink(pts_path, link_path) < 0) {
        fprintf(stderr, "bt_hci_bridge: symlink(%s -> %s): %s\n", link_path, pts_path, strerror(errno));
        close(ptm);
        return -1;
    }
    fprintf(stderr, "bt_hci_bridge: PTY ready %s -> %s\n", link_path, pts_path);
    return ptm;
}

int main(int argc, char **argv) {
    int dev_idx = 0;
    const char *link_path = LINK_PATH;
    if (argc >= 2)
        dev_idx = atoi(argv[1]);
    if (argc >= 3)
        link_path = argv[2];

    setvbuf(stderr, NULL, _IOLBF, 0);
    fprintf(stderr, "bt_hci_bridge: starting for hci%d -> %s\n", dev_idx, link_path);

    int hci_fd = open_hci_user(dev_idx);
    if (hci_fd < 0) {
        fprintf(stderr, "bt_hci_bridge: timed out waiting for hci%d\n", dev_idx);
        return 1;
    }
    int ptm = open_pty_link(link_path);
    if (ptm < 0) {
        close(hci_fd);
        return 1;
    }

    uint8_t *tx_buf = malloc(PKT_BUF_SIZE);
    uint8_t *rx_buf = malloc(PKT_BUF_SIZE);
    if (!tx_buf || !rx_buf) {
        fprintf(stderr, "bt_hci_bridge: OOM\n");
        return 1;
    }
    size_t tx_len = 0;

    for (;;) {
        struct pollfd pfds[2];
        pfds[0].fd = hci_fd;
        pfds[0].events = POLLIN;
        pfds[0].revents = 0;
        pfds[1].fd = ptm;
        pfds[1].events = POLLIN;
        pfds[1].revents = 0;

        int rc = poll(pfds, 2, -1);
        if (rc < 0) {
            if (errno == EINTR)
                continue;
            fprintf(stderr, "bt_hci_bridge: poll: %s\n", strerror(errno));
            break;
        }

        if (pfds[0].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            fprintf(stderr, "bt_hci_bridge: hci%d closed/hung up (revents=0x%x)\n",
                    dev_idx, pfds[0].revents);
            break;
        }

        if (pfds[0].revents & POLLIN) {
            ssize_t n = read(hci_fd, rx_buf, PKT_BUF_SIZE);
            if (n > 0) {
                if (write_all(ptm, rx_buf, (size_t)n) < 0) {
                    if (errno != EIO && errno != EAGAIN) {
                        fprintf(stderr, "bt_hci_bridge: ptm write: %s\n", strerror(errno));
                    }
                }
            } else if (n < 0 && errno != EINTR && errno != EAGAIN) {
                fprintf(stderr, "bt_hci_bridge: hci read: %s\n", strerror(errno));
                break;
            }
        }

        if (pfds[1].revents & POLLIN) {
            ssize_t n = read(ptm, tx_buf + tx_len, PKT_BUF_SIZE - tx_len);
            if (n > 0) {
                tx_len += (size_t)n;
                while (tx_len > 0) {
                    size_t need = h4_expected_len(tx_buf, tx_len);
                    if (need == (size_t)-1) {
                        fprintf(stderr, "bt_hci_bridge: dropping invalid H4 type 0x%02x\n", tx_buf[0]);
                        memmove(tx_buf, tx_buf + 1, tx_len - 1);
                        tx_len--;
                        continue;
                    }
                    if (need == 0)
                        break;
                    if (need > PKT_BUF_SIZE) {
                        fprintf(stderr, "bt_hci_bridge: oversized H4 pkt %zu, resetting buffer\n", need);
                        tx_len = 0;
                        break;
                    }
                    if (tx_len < need)
                        break;
                    if (write_all(hci_fd, tx_buf, need) < 0) {
                        fprintf(stderr, "bt_hci_bridge: hci write (len=%zu): %s\n",
                                need, strerror(errno));
                    }
                    tx_len -= need;
                    if (tx_len > 0)
                        memmove(tx_buf, tx_buf + need, tx_len);
                }
            } else if (n == 0 || (n < 0 && errno == EIO)) {
                /* Slave disconnected; sleep briefly to avoid busy spin */
                tx_len = 0;
                usleep(50000);
            } else if (n < 0 && errno != EINTR && errno != EAGAIN) {
                fprintf(stderr, "bt_hci_bridge: ptm read: %s\n", strerror(errno));
                usleep(50000);
            }
        } else if (pfds[1].revents & POLLHUP) {
            /* No slave open yet on PTY; wait briefly so poll doesn't spin */
            tx_len = 0;
            usleep(50000);
        }
    }

    unlink(link_path);
    close(ptm);
    close(hci_fd);
    free(tx_buf);
    free(rx_buf);
    return 1;
}
