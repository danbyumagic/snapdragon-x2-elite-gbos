# Googlebook OS on Snapdragon X2 Elite (`glymur`)

Bare-metal port of **Googlebook OS (Android 17 Desktop, `mica`)** for **Qualcomm Snapdragon X2 Elite (`glymur`)** laptops — developed and verified on the **ASUS Zenbook A16 (`UX3607OA`)** — running a patched **Linux `7.3.10`** kernel (based on [`FixItFoundry/zenbook-a16-linux`](https://github.com/FixItFoundry/zenbook-a16-linux)) instead of backporting Snapdragon X2 hardware support to Android's stock `6.18` kernel.

Supports both **external USB-C SSD** booting and a **single-partition internal NVMe install** (loop-mounted images inside `/gbos/` on an existing Linux partition, booted via GRUB without repartitioning or touching Windows).

> **Note on proprietary files:** This repository contains **only** open-source kernel patches, kernel config fragments, stage-0 initramfs/bootkit scripts, the `bt_hci_bridge` C helper, and build/install scripts. No proprietary Android/Googlebook OS system images or Qualcomm/ASUS firmware blobs are distributed here — you must supply your own.

---

## Hardware Status

| Subsystem | Status | Notes |
| --- | --- | --- |
| **Display (`2880×1800` OLED eDP)** | Working | Native `msm` DPU/eDP + seamless **120 ↔ 60 Hz dynamic refresh rate** via [`0005-drm-msm-seamless-edp-refresh.patch`](patches/kernel/0005-drm-msm-seamless-edp-refresh.patch) (zero flicker/underruns). |
| **GPU (Adreno X2-85)** | Working | Hardware-accelerated Freedreno/Mesa GLES desktop (experimental Turnip Vulkan toggle via `VULKAN_DESKTOP=1`). |
| **Speakers & Mic (4× WSA8845 + VA DMIC)** | Working | Full 4-speaker stereo routing (`WSA` Left + `WSA2` Right) via [`0007-asoc-qcom-x1e80100-stereo-wsa-wsa2-routing.patch`](patches/kernel/0007-asoc-qcom-x1e80100-stereo-wsa-wsa2-routing.patch) and AudioReach ALSA tuning in [`bootkit/hook.sh`](bootkit/hook.sh). |
| **Wi-Fi 7 (`QCC2072` / `ath12k`)** | Working | Full connectivity via mainline `ath12k_wifi7` + A16 board overrides. |
| **Bluetooth (`QCC2072` / `hci_qca`)** | Working | Bridged to Android's Cuttlefish Bluetooth AIDL HAL via [`bootkit/bt_hci_bridge.c`](bootkit/bt_hci_bridge.c) (`HCI_CHANNEL_USER` → PTY). |
| **Keyboard, Backlight & Touchpad** | Working | `hid-asus` + `i2c-hid-of` + writable `asus::kbd_backlight/brightness`. |
| **Battery & USB-PD Charging** | Working | Fixed plugged-in uevent storm / Binder crash via [`0006-power-supply-qcom-battmgr-fix-x1e80100-usb-online-storm.patch`](patches/kernel/0006-power-supply-qcom-battmgr-fix-x1e80100-usb-online-storm.patch). |
| **Sleep / Lid-Close (`s2idle`)** | Working | Real `s2idle` sleep & ~0.57 s lid-open wake to lockscreen (`unsynced_count=0` via 2-pass modalias coldplug in `bootkit/hook.sh`). Side EC LED still blinks during sleep — tracked in [`TODO.md`](TODO.md). |
| **Linux Terminal (Android AVF / KVM)** | Working | `/dev/kvm`, `/dev/vhost-vsock`, `/dev/vhost-net`, and preloaded `nf_conntrack_ftp`/`pptp` + NAT helpers for VM tethering. |
| **Internal NVMe Single-Partition Boot** | Working | Loop-mounted `super.img`, `metadata.img`, sparse `userdata.img` inside `/gbos/` via standalone GRUB drop-in (`/etc/grub.d/42_googlebook_os`). |
| **Webcam (`OV02C10`)** | Not yet wired | Deferred — see [`TODO.md`](TODO.md). |

---

## Repository Layout

```text
├── bootkit/
│   ├── stage0_init.sh        # Stage-0 initramfs: loads early drivers, mounts super/metadata/userdata (GPT or loop-image mode), fakes utsrelease, switch_root -> Android init
│   ├── hook.sh               # A16 hardware bring-up: 2-pass modalias coldplug, AudioReach mixer, s2idle power rules, netfilter/AVF helpers, BT bridge, crash-loop masking, logging
│   ├── bt_hci_bridge.c       # Userspace HCI_CHANNEL_USER <-> PTY bridge for Android Cuttlefish Bluetooth AIDL HAL
│   ├── ashmem_test.c         # Self-test for the memfd-backed /dev/ashmem shim
│   ├── partresize.c          # Helper for GPT/partition resizing
│   ├── gbos.cfg              # Runtime overrides (GPU_MODE, VULKAN_DESKTOP, ALLOW_S2IDLE, PM_TEST, DENSITY, DEBUG_LOGS)
│   └── entries/              # systemd-boot entries for external USB-C SSD boot
├── configs/
│   ├── gbos-on-fixitfoundry.config  # Canonical Android 17 / GBOS overlay applied directly onto FixItFoundry's 7.3.10 kernel/stable/config
│   ├── a16-lean.config       # Legacy lean Qualcomm/Glymur config fragment
│   ├── android-a16.config    # Legacy Android binder/ashmem/PSI/wakelocks fragment
│   ├── bpf-btf-fix.config    # eBPF/BTF options required by Android netd/bpfloader
│   ├── cgroup-net-fix.config # cgroup v2 & networking options for Android
│   ├── kvm-avf.config        # KVM / vhost-vsock / vhost-net for Android Virtualization Framework (Linux Terminal)
│   ├── selinux-fix.config    # SELinux permissive support
│   └── xfrm-netd-fix.config  # XFRM/IPsec options required by netd
├── patches/kernel/
│   ├── 0001-mm-memfd-ashmem-shim.patch
│   ├── 0002-selinux-gbos-permissive.patch
│   ├── 0003-uts-writable-osrelease.patch
│   ├── 0004-drm-allow-dumb-buffers-on-render-node.patch
│   ├── 0005-drm-msm-seamless-edp-refresh.patch
│   ├── 0006-power-supply-qcom-battmgr-fix-x1e80100-usb-online-storm.patch
│   └── 0007-asoc-qcom-x1e80100-stereo-wsa-wsa2-routing.patch
├── scripts/
│   ├── build_image.py            # Assembles flashable 4-partition GPT external-SSD image
│   ├── build_initramfs.sh        # Builds initramfs-stage0.cpio.gz
│   ├── build_vendor_a16.py       # Patches vendor_a.img (Mesa, minigbm, audio/display HAL wiring)
│   ├── flash_external_ssd.sh     # Safe external-SSD flasher (refuses nvme0n1)
│   ├── gen_lean_a16_config.py    # Generates configs/a16-lean.config from upstream stable config
│   ├── grow_data.sh              # Expands GBOS_DATA partition on external SSD
│   ├── install_internal_ubuntu.sh# Single-partition internal NVMe installer + GRUB entry for Ubuntu dual-boot
│   └── patch_minigbm_msm.py      # Patches minigbm for msm DRM
├── TODO.md                   # Open tasks & known issues
└── HANDOFF.md                # Technical architecture & debugging notes
```

---

## How It Works

1. **Kernel (`Linux 7.3.10`):** Built on top of `FixItFoundry/zenbook-a16-linux`'s `patches/stable/` series plus the 7 Android/A16 patches in [`patches/kernel/`](patches/kernel/). The kernel `.config` is rebased directly onto FixItFoundry's verified `7.3.10` `kernel/stable/config` (preserving 48-bit VA/PA, `LPA2=n`, `PREEMPT_LAZY`, `NO_HZ_FULL`, `HZ=1000`, `IOMMU_DEFAULT_DMA_LAZY`, `DRM_SIMPLEDRM=y`, and `MODVERSIONS=y`) with [`configs/gbos-on-fixitfoundry.config`](configs/gbos-on-fixitfoundry.config) adding Android 17 requirements (`BINDER`, `MEMFD_ASHMEM_SHIM`, `IKCONFIG_PROC`, `EROFS_FS`, `SELINUX`, `KVM`/AVF, netd/XFRM, and `# CONFIG_HID_BATTERY_STRENGTH is not set` so the ELAN I2C touchscreen doesn't expose a 0% battery).
2. **Stage-0 Initramfs ([`bootkit/stage0_init.sh`](bootkit/stage0_init.sh)):** Boots before Android `init`, loads early regulators (`fixed`), `qcom_hwspinlock`, `smp2p`, DMA, SPMI/PMIC, and PCIe/USB PHYs, runs FixItFoundry's pre-root DSP bring-up (`snd_soc_wsa884x` + `qcom_pd_mapper` + `qcom_q6v5_pas`, waiting for `soccp=attached, adsp=running, cdsp=running` before root mount), attaches `super` (via `dmctl` linear mappings), `/metadata`, and `/data` (either from GPT partitions on an external SSD or from loop-mounted `.img` files in `/gbos/` on the internal NVMe), isolates the host partition via a `1 MiB` tmpfs bind-mount at `/postinstall/gbos`, sets a `6.18.10-android17-a16gbos1+` `utsrelease` compatibility string, and `switch_root`s into Android `init`.
3. **Hardware Hook ([`bootkit/hook.sh`](bootkit/hook.sh)):** Mounts `modules.erofs` at `/lib/modules`, performs a **2-pass modalias coldplug** (binding parent + child MFD/I2C/GLINK `sync_state()` consumers so `unsynced_count=0` for `s2idle`), preloads WPA2/WPA3/PMF crypto (`ccm`, `cmac`, `aes_ce_ccm`, `ghash_ce`) + netfilter/conntrack helpers for Android `netd` & AVF, configures 4-speaker stereo AudioReach routing, applies FixItFoundry's `s2idle` wakeup/runtime-PM/SCMI-devfreq rules, launches `bt_hci_bridge` + Cuttlefish Bluetooth HAL, masks unused ChromeOS/QTI crash-looping `.rc` services and absent Sensors VINTF manifest, and guards `fstab.android-desktop` so Windows and host partitions are never touched by `vold`.

---

## Installation

### Option 1: External USB-C NVMe SSD
After building `dist/gbos-zenbook-a16-17068098.img` (using `scripts/build_image.py` with your own Android 17 `mica` `super.img` and A16 firmware):

```bash
lsblk -o NAME,SIZE,TRAN,MODEL,SERIAL
sudo ./scripts/flash_external_ssd.sh /dev/sdX   # refuses nvme0n1
sudo ./scripts/grow_data.sh /dev/sdX            # optional: expand userdata
```

Boot via UEFI boot menu (`Esc` / `F8` at power-on) and select the external SSD.

### Option 2: Single-Partition Internal NVMe (Alongside Ubuntu + Windows)
Once tested on an external SSD, run [`scripts/install_internal_ubuntu.sh`](scripts/install_internal_ubuntu.sh) from Ubuntu on the Zenbook A16:

```bash
sudo ./scripts/install_internal_ubuntu.sh --userdata-gb 48
```

This copies the kernel, DTB, initramfs, `modules.erofs`, `hook.sh`, firmware, and `super.img` into `/gbos/` on your existing Ubuntu ext4 partition, creates a sparse `userdata.img` (with `discard`), and installs a standalone GRUB drop-in at `/etc/grub.d/42_googlebook_os` — **zero repartitioning, Windows untouched**.

---

## Runtime Configuration (`/gbos/gbos.cfg`)

Key optional toggles in [`bootkit/gbos.cfg`](bootkit/gbos.cfg):
- `ALLOW_S2IDLE=0` — Hold a `gbos_no_s2idle` wakelock to disable `s2idle` if debugging sleep.
- `PM_TEST=freezer|devices|platform` — Run Linux `/sys/power/pm_test` stage bisection on suspend.
- `VULKAN_DESKTOP=1` — Enable experimental Turnip Vulkan HWUI/RenderEngine.
- `GPU_MODE=softpipe` — Force software rendering (safe mode).
- `DENSITY=<dpi>` — Override `ro.sf.lcd_density`.

---

## Roadmap

See [`TODO.md`](TODO.md) for the current list of open items (EC side LED / `qcom_stats` deep-sleep residency, persistent RTC offset, webcam, SELinux xattrs, etc.).

## Credits

- [`FixItFoundry/zenbook-a16-linux`](https://github.com/FixItFoundry/zenbook-a16-linux) — Upstream Linux `7.3.10` kernel patches, device tree, audio topology, and `s2idle` power rules for the ASUS Zenbook A16 (`UX3607OA`).
- [`omacom/omarchy-pkgs`](https://github.com/omacom/omarchy-pkgs) — Glymur `s2idle` power/sleep work.
- Upstream Linux, Qualcomm (`msm`, `ath12k`, `audioreach`, `qcom_q6v5_pas`), Mesa Freedreno/Turnip, and AOSP/Cuttlefish contributors.
