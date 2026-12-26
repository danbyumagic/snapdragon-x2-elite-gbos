# Snapdragon X2 Elite (`glymur`) Googlebook OS Port — Technical Handoff Summary

*Last updated: December 26, 2026*

## 1. Project Overview
- **Goal:** Bare-metal port of **Googlebook OS** (Android 17, `Dell/mica`, build `17068098_CL3B.260622.301.R2`) for **Qualcomm Snapdragon X2 Elite (`glymur`)** laptops (developed & verified on an **ASUS Zenbook A16 `UX3607OA`**), running Linux **`7.3.10-dirty`** (with UTS `osrelease` switched to `6.18.10-android17-a16gbos1+` right before `switch_root` for Android 17 `netbpfload` compatibility).
- **Current Deployment:** Installed on the **internal NVMe** inside a single `/gbos/` directory on the user's existing Ubuntu ext4 partition (sparse `userdata.img`, zero repartitioning, booted via a standalone GRUB drop-in at `/etc/grub.d/42_googlebook_os`), while keeping Windows and Ubuntu untouched. Also supports booting from an external USB-C SSD (`GBOS_ESP` / `GBOS_SUPER` / `GBOS_META` / `GBOS_DATA`).
- **GitHub Repository:** `https://github.com/danbyumagic/snapdragon-x2-elite-gbos` (`main` branch).

---

## 2. Current Hardware & Software Status

### Working & Verified on Real Hardware
- **Display & GPU:** 2880×1800 OLED (`Samsung ATNA60HR07-0`, `samsung,atna33xc20`) with hardware Adreno X2 GLES (`Mesa freedreno`) + Turnip Vulkan available.
- **Dynamic Refresh Rate (`120 ↔ 60 Hz`):** Seamless zero-modeset VFP-only eDP DRR (`vtot 1920 ↔ 3840` at constant `709,633 kHz` pixel clock) via custom `msm` kernel patch (`msm.seamless_edp_drr=Y`). No flicker, no DPU underruns. *(Note: `msm.psr_enabled=1` must stay disabled.)*
- **Audio (4-Speaker Stereo):** Smooth, stereo AudioReach playback across all 4 WSA8845 speakers (`WooferLeft`/`TweeterLeft` on `WSA`, `WooferRight`/`TweeterRight` on `WSA2`), tuned with `tinyalsa` `period_count=6`, `period_size_multiplier=6`, `host_latency_ms=0`.
- **Wi-Fi 7:** `ath12k_wifi7` (`QCC2072`) with `ieee80211_regdom=US`.
- **Bluetooth:** `hci0` (`btqca` / `hci_uart`) bridged via custom `bt_hci_bridge` (`HCI_CHANNEL_USER` → `/dev/gbos_bt` PTY) to Cuttlefish Bluetooth AIDL HAL (`android.hardware.bluetooth-service.cuttlefish`).
- **Battery & Charging:** `qcom-battmgr-bat` + `ucsi_glink`, crash-free on both battery and USB-C PD charging.
- **Input & EC:** Keyboard, touchpad, touchscreen, stylus, keyboard backlight (`asus::kbd_backlight`), and magnetic Hall lid sensor (`gpio-keys` / `SW_LID`).
- **Sleep & Wake (`s2idle`):** Real `s2idle` sleep and ~0.57 s lid-open wake to lockscreen verified working (`unsynced_count=0` via 2-pass modalias coldplug in `bootkit/hook.sh`, `schedutil` governor, FixItFoundry Wi-Fi/USB wakeup rules). Remaining polish: ASUS EC side LED keeps blinking during sleep — tracked in `TODO.md`.
- **Linux Terminal & Antigravity:** KVM VHE (`/dev/kvm`, `/dev/vhost-vsock`, `/dev/vhost-net`, `/dev/tun`) + Debian Linux VM (`crosvm` / AVF) + VM tethering (`avf_tap_2048`) + Antigravity Android app connecting over SSH (`127.0.0.1:2222`).
- **Storage & Memory:** Sparse ext4 `userdata.img` (mounted with `discard`), 24 GB LZ4 `zram`.

### Known Limitations / Deferred Items
1. **Webcam (`OV02C10`):** Explicitly deferred by the user (requires Qualcomm CamSS/CCI/ISP bring-up).
2. **Phone Streaming (Cross-Device Services / Phone Hub):** Likely blocked by missing hardware Key Attestation / Google Security Chip (GSC `/dev/tpm0`, `verifiedbootstate=orange`, `KeyAttestationHandler` `KeyStoreException`). User may want root later to hide/disable the Phone button in the taskbar.
3. **Noisy Stock Vendor Services (Easy Cleanup):** `timberslide`, `audioadsprpcd`, and `touchpad-inhibitor` crash-loop/retry in the background (masked cleanup queued to further improve idle battery).
4. **Polish Items Queued:**
   - Fix `unlabeled` SELinux xattrs in `scripts/build_vendor_a16.py` (currently booting with `enforcing=0 gbos_permissive`).
   - Persist RTC epoch offset across boots.
   - Test removing `clk_ignore_unused pd_ignore_unused` from GRUB cmdline for even deeper `s2idle` power savings.

---

## 3. Architecture & Boot Flow

### Boot Chain (Internal NVMe Loop Mode)
1. **GRUB (`/etc/grub.d/42_googlebook_os`)** loads `/gbos/Image`, `/gbos/initramfs-stage0.cpio.gz`, and `/gbos/glymur-asus-zenbook-a16-ux3607oa.dtb` with:
   - `gbos.root=UUID=<ubuntu-ext4-uuid> gbos.dir=/gbos`
   - `firmware_class.path=/postinstall/gbos/firmware`
   - `enforcing=0 gbos_permissive androidboot.selinux=permissive androidboot.verifiedbootstate=orange`
   - `androidboot.vendor.apex.com.android.hardware.keymint.strongbox.desktop=none`
   - `androidboot.vendor.apex.com.android.hardware.audio.desktop=none`
2. **`bootkit/stage0_init.sh` (PID 1 in `initramfs-stage0.cpio.gz`)**:
   - Loads early SPMI/PMIC/USB/PCIe PHY (`phy_qcom_qmp_pcie`) modules.
   - Mounts `gbos.root` (or `GBOS_ESP` FAT32 on external SSD) and allocates persistent log directory `/gbos/logs/boot-N/`.
   - Loads display/GPU modules (`dispcc_glymur`, `gpucc_glymur`, `panel_samsung_atna33xc20`, `msm`) **from initramfs** *(critical gotcha: `msm.ko` is loaded here BEFORE `modules.erofs` is mounted, so any `msm.ko` change MUST rebuild `initramfs-stage0.cpio.gz`)*.
   - Attaches `super.img` to `/dev/loop7`, mounts EROFS partitions (`system_a`, `system_ext_a`, `product_a`, `vendor_a`, `system_dlkm_a`, `vendor_dlkm_a`) via `loop0..5`, and creates `dm-linear` nodes via `dmctl`.
   - Sources `/gbos/hook.sh`.
   - In loop mode, attaches `metadata.img` (`/dev/loop8`) and sparse `userdata.img` (`/dev/loop9`, mounted with `discard`).
   - Isolates Ubuntu's `/` from Android by mounting a 1 MB `tmpfs` on `/new/postinstall` and bind-mounting **only** `/gbos` → `/new/postinstall/gbos`.
   - Switches `/proc/sys/kernel/osrelease` to `6.18.10-android17-a16gbos1+` (for Android 17 `netbpfload`), then `exec switch_root /new /system/bin/init selinux_setup`.
3. **`bootkit/hook.sh` (editable directly in `/gbos/hook.sh` without rebuilding kernel/initramfs)**:
   - Mounts `/gbos/modules.erofs` on `/dev/loop13` → `/lib/modules`.
   - Preloads `cfg80211` (`ieee80211_regdom=US`), Wi-Fi, BT, audio, AVF (`tap`, `vhost_net`), and `netd` netfilter + conntrack helper modules (`nf_conntrack_ftp`, `nf_conntrack_pptp`, `nf_nat_ftp`, `nf_nat_pptp`, `xt_*`).
   - Holds back `snd_soc_wcd9378` until `7630000.soundwire` finishes `qcom_swrm_init()` to prevent a 5s probe deadlock.
   - Stages `bt_hci_bridge` + `android.hardware.bluetooth-service.cuttlefish` to `/dev`.
   - Installs a lightweight Android post-boot init script (in the masked `suspend_diagnostics.rc` slot) that sets permissions on `/dev/wlan`, `/dev/kvm`, `/dev/vhost-vsock`, `/dev/vhost-net`, `/dev/tun`, `asus::kbd_backlight`, enables `s2idle` + `schedutil` + PCIe runtime PM, configures 4-speaker `tinymix` stereo routing (`WSA` + `WSA2`), and saves boot logs (`android-dmesg.txt`, `android-logcat.txt`, `hw-postboot.txt`, `display-info.txt`, `sf-dump.txt`, `bt-bridge.log`) to `/postinstall/gbos/logs/boot-N/`.

---

## 4. Kernel Patches (`patches/kernel/`)
All patches apply cleanly on top of the `7.3.10-dirty` Qualcomm/Glymur tree:
1. `0001-mm-memfd-ashmem-shim.patch` — Android ashmem ioctl shim on memfd.
2. `0002-selinux-gbos-permissive.patch` — `gbos_permissive` boot flag for permissive SELinux bring-up.
3. `0003-uts-writable-osrelease.patch` — Writable `/proc/sys/kernel/osrelease` so stage0 can present `6.18.10` to Android 17 `netbpfload`.
4. `0004-drm-allow-dumb-buffers-on-render-node.patch` — Allows dumb buffer ioctls on render nodes for minigbm/gralloc.
5. `0005-drm-msm-seamless-edp-refresh.patch` — Seamless eDP vertical-timing DRR (`120 ↔ 60 Hz`) in `msm_atomic_check()` / `dpu_crtc_atomic_begin()` without full modeset (`msm.seamless_edp_drr`, default `Y`).
6. `0006-power-supply-qcom-battmgr-fix-x1e80100-usb-online-storm.patch` — Fixes upstream `qcom_battmgr.c` bug on `QCOM_BATTMGR_X1E80100`/Glymur where `BATTMGR_BAT_STATUS` and `USB_ONLINE` fought over `battmgr->usb.online` (`0 ↔ 1`), causing a 40 Hz uevent storm while charging that overflowed `system_server`'s async Binder buffer (`-28`) and triggered RescueParty reboots.
7. `0007-asoc-qcom-x1e80100-stereo-wsa-wsa2-routing.patch` — Routes 2-channel stereo playback across `WSA` (bit 0 = Left: `WooferLeft`+`TweeterLeft`) and `WSA2` (bit 2 = Right: `WooferRight`+`TweeterRight`) on 4-speaker `WSA+WSA2` cards instead of sending both channels to bits 0–1 (left side only).

---

## 5. Key Files & Scripts in Repo
- `bootkit/stage0_init.sh` — PID 1 initramfs script (supports both external `GBOS_ESP` and internal `gbos.root=` loop mode).
- `bootkit/hook.sh` — Runtime module loading, audio mixer, BT staging, AVF permissions, and post-boot logger.
- `bootkit/gbos.cfg` — User-editable boot options (`GPU_MODE`, `SHELL_AT`, `ZRAM`, `DEBUG_LOGS`, etc.).
- `bootkit/bt_hci_bridge.c` — Bridges Linux `hci0` (`HCI_CHANNEL_USER`) to Cuttlefish BT HAL over a PTY.
- `scripts/build_initramfs.sh` — Rebuilds `build/initramfs-stage0.cpio.gz` (includes `msm.ko` and early modules).
- `scripts/install_internal_ubuntu.sh` — Ubuntu installer/updater/uninstaller for `/gbos/` + `/etc/grub.d/42_googlebook_os`.
  - Install: `sudo bash install_internal_ubuntu.sh --userdata-size 128G`
  - Update boot files only: `sudo bash install_internal_ubuntu.sh --update-boot-only`
  - Uninstall: `sudo bash install_internal_ubuntu.sh --uninstall`
- `scripts/build_vendor_a16.py` & `scripts/build_image.py` — Vendor overlay and full external SSD image builders.

---

## 6. Critical Build & Maintenance Gotchas
1. **`msm.ko` lives in BOTH `initramfs-stage0.cpio.gz` AND `modules.erofs`:** Always rebuild `initramfs-stage0.cpio.gz` (`bash scripts/build_initramfs.sh`) whenever `msm.ko` changes, because `stage0_init.sh` loads `msm.ko` before `modules.erofs` is mounted.
2. **Kernel module compilation:** Do NOT run single-module `make drivers/.../foo.ko` (kbuild skips `Module.symvers` and fails at `MODPOST`); always run `make -C build/linux-src O=.../build/linux-obj ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j$(nproc) modules`.
3. **Android disables kernel module auto-loading (`kmod`):** Any netfilter, conntrack helper, or driver module needed by Android userspace (`netd`, `crosvm`, etc.) MUST be explicitly `modprobe`d in `bootkit/hook.sh`.
4. **Fast updates on internal NVMe:** Most fixes only require copying `hook.sh`, `modules.erofs`, or `initramfs-stage0.cpio.gz` directly into `/gbos/` from Ubuntu — no need to rebuild `Image` or `super.img`.
5. **Grabbing logs from Ubuntu:**
   ```bash
   LATEST=$(ls -dv /gbos/logs/boot-* | tail -n 1)
   sudo tar -C /gbos/logs -czf ~/Downloads/"$(basename "$LATEST")".tar.gz "$(basename "$LATEST")"
   sudo chown "$USER:$USER" ~/Downloads/"$(basename "$LATEST")".tar.gz
   ```
6. **Current Verified SHA-256 Prefixes (16 chars, from `dist/SHA256SUMS`):**
   - `Image`: `54a621c0fd6de1f5`
   - `glymur-asus-zenbook-a16-ux3607oa.dtb`: `22c4fd666a69fb27`
   - `initramfs-stage0.cpio.gz`: `d113949cd471367d`
   - `modules.erofs`: `06cb6cdd85282801`
   - `hook.sh`: `5fe07075d1c4b5b4`
   - `bt_hci_bridge`: `a43161402111e3d9`
   - `android.hardware.bluetooth-service.cuttlefish`: `8ccd8b3ee334c299`
