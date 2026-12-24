# Googlebook OS on ASUS Zenbook A16 (UX3607OA) — External SSD Port

Bare-metal external-SSD port of Googlebook OS **Android 17 (`mica`, `17068098_CL3B.260622.301.R2`)** for the **ASUS Zenbook A16 (`UX3607OA`, Snapdragon X2 Elite / `glymur`)**, booting a patched **Linux `7.3.10-a16gbos1+-dirty`** kernel rather than backporting X2 hardware support to Google's `android17-6.18` kernel.

> **Internal SSD / Windows safety:** Nothing in this image or its flashing scripts modifies the internal NVMe drive (`nvme0n1`). `scripts/flash_external_ssd.sh` refuses to target `nvme0n1`, and `bootkit/hook.sh` strips Android `vold`'s `nvme[1-9]` and `usb` auto-mount rules so neither Windows nor the mounted `GBOS_ESP` FAT32 partition is touched by `fsck` or `vold`.

## Deliverables

| File | Logical / Actual Size | Purpose |
| --- | --- | --- |
| `dist/gbos-zenbook-a16-17068098.img` | `8.7 GiB` logical / `3.8 GiB` sparse | Flashable 4-partition GPT external-SSD image (`GBOS_ESP`, `GBOS_SUPER`, `GBOS_META`, `GBOS_DATA`) |
| `dist/gbos-a16-bootkit.tar.gz` | `47 MiB` | Lightweight ESP tree (`EFI/`, `loader/`, `Image`, DTB, initramfs, `gbos/`) + flash/grow scripts |
| `dist/SHA256SUMS` | `727 B` | Verified SHA-256 checksums for all release and key build artifacts |

### GPT Partition Layout (`dist/gbos-zenbook-a16-17068098.img`)

| # | Name | Sectors | Size | Type | Contents |
| --- | --- | --- | --- | --- | --- |
| 1 | `GBOS_ESP` | `2048–2099199` | `1024.0 MiB` | `EF00` (FAT32) | `systemd-bootaa64.efi`, `Image`, DTB, `initramfs-stage0.cpio.gz`, `gbos/{gbos.cfg,hook.sh,super.layout,modules.erofs,firmware/,tweaks/,logs/}` |
| 2 | `GBOS_SUPER` | `2099200–9641983` | `3.6 GiB` | `8300` (raw) | `build/super.img` (`system_a`, patched `vendor_a`, `product_a`, `system_ext_a`, `system_dlkm_a`, `vendor_dlkm_a`) |
| 3 | `GBOS_META` | `9641984–9773055` | `64.0 MiB` | `8300` (ext4) | Android `/metadata` (`^encrypt,^metadata_csum`) |
| 4 | `GBOS_DATA` | `9773056–18161663` | `4.0 GiB` | `8300` (ext4) | Android `/data` (`^encrypt,^metadata_csum`, expandable via `scripts/grow_data.sh`) |

---

## 1. Quick-Start: Flash to External USB-C NVMe SSD

### Linux

```bash
cd /home/antigravity/zenbook-a16-gbos
sha256sum -c dist/SHA256SUMS

# Identify your external USB-C SSD (e.g. /dev/sda) — DO NOT use nvme0n1
lsblk -o NAME,SIZE,TRAN,MODEL,SERIAL

# Flash image (prompts for ERASE-/dev/sdX confirmation, refuses nvme0n1)
sudo ./scripts/flash_external_ssd.sh /dev/sdX

# Optional: relocate backup GPT and expand GBOS_DATA to fill the external SSD
sudo ./scripts/grow_data.sh /dev/sdX
```

### Windows

1. Flash `dist/gbos-zenbook-a16-17068098.img` to the external USB-C SSD using **balenaEtcher** or **Rufus** (DD Image mode). Verify the target drive letter/model carefully before writing.
2. On first boot, `/data` works out of the box at `4.0 GiB`. To expand `GBOS_DATA` later, boot a Linux live USB and run `sudo ./scripts/grow_data.sh /dev/sdX`.

---

## 2. Zenbook A16 (`UX3607OA`) BIOS & Boot Entries

1. Enter UEFI Setup (`F2` at power-on) and **disable Secure Boot** (the custom `systemd-bootaa64.efi` and `Image` are unsigned).
2. Connect the external USB-C NVMe enclosure. Note that Linux currently runs external USB-C NVMe at **10 Gbps max** (USB4 is not yet supported).
3. Use the boot menu (`Esc` at startup) to select the external SSD (`EFI/BOOT/BOOTAA64.EFI`).
4. `systemd-boot` displays three entries (`timeout 5`):
   - **`gbos-a16.conf` (default):** Freedreno Adreno X2 GLES (`ro.hardware.egl=mesa`, Turnip Vulkan library staged, `ro.hwui.use_vulkan=false`), `asus_glymur_ec.fan_profile=2`, `gbos_permissive`.
   - **`gbos-a16-swrender.conf` (safe mode):** Forces CPU software rendering (`gbos.gpu=softpipe`, `LIBGL_ALWAYS_SOFTWARE=1`, `GALLIUM_DRIVER=softpipe`) and verbose logs if the Adreno X2 GPU hangs.
   - **`gbos-a16-shell.conf` (recovery shell):** Drops into an interactive `busybox` shell (`gbos.shell=pre_android`) right after mounting `GBOS_SUPER`, `GBOS_META`, and `GBOS_DATA`, before `switch_root`.

---

## 3. Component Versions, Patches & Checksums

### Upstream Repositories & Builds

| Component | Version / Commit |
| --- | --- |
| Googlebook OS base | `Dell/mica/mica:17/CL3B.260622.301.R2/17068098:user/release-keys` |
| Cuttlefish reference blobs | `aosp_cf_arm64_only_phone-img-16373615` (software KeyMint/Gatekeeper, `hwc3-drm`, `minigbm`, boot-control, audio APEX) |
| Linux kernel | `7.3.10-a16gbos1+-dirty` (`linux` commit `ea5adf2e9`, 2026-12-19) |
| `FixItFoundry/zenbook-a16-linux` | `abc6bc4` (2026-12-21, `pkg19` — **257 patches** applied from `patches/stable/series`) |
| `linuxkid473/gbos-x86` | `cd3c1b4` (2026-12-19) |
| `skylartaylor/gbos-vm` | `3b08ed2` (2026-10-08) |
| `audioreach-topology` | `31eaaac` (2026-11-26) → `GLYMUR-A16.tplg` |
| `erofs-utils` | `1.9.4` (`f36cadb`, 2026-08-19, compiled in `tools/erofs-utils/bin/`) |
| Mesa (ARM64 Android API 35, NDK `28.2.13676358`) | `26.2.4` + `gbos-vm/patches/mesa-android-mapper5.patch` (Freedreno + Softpipe GLES, Turnip Vulkan) |
| ASUS `UX3607OA` firmware package | `SOCPackage_forWebSite_Qualcomm_Z_V1.312.4500.0_50616.exe` + upstream `linux-firmware` (`ath12k/QCC2072/hw1.0`, `qca/ornbt*`, `qcom/gen80100_*`) |

### Local Kernel Patches & Config Overlays

- `patches/kernel/0001-mm-memfd-ashmem-shim.patch`: Mainline-compatible `CONFIG_MEMFD_ASHMEM_SHIM` on `mm/shmem.c` (no `drivers/staging/android` dependency).
- `patches/kernel/0002-selinux-gbos-permissive.patch`: Adds `gbos_permissive` boot parameter to `security/selinux/selinuxfs.c` (ignores `setenforce 1` from `user` builds).
- `configs/a16-lean.config`: Lean config built over `arm64 defconfig` keeping all hardware entries from `zenbook-a16-linux/kernel/required.config`, with `CONFIG_DEBUG_INFO_NONE=y`, `CONFIG_DEBUG_INFO_BTF` off, and `CONFIG_UBSAN` off (1,359 stripped `.ko` modules packed into `gbos/modules.erofs` to avoid FAT32 case-insensitive collisions on netfilter modules).
- `configs/android-a16.config`, `configs/selinux-fix.config`, `configs/cgroup-net-fix.config`: Enable Binder/BinderFS, `CONFIG_MEMFD_ASHMEM_SHIM`, EROFS/DM-verity/DM-snapshot, SELinux (`CONFIG_SECURITY_NETWORK=y`), `CONFIG_CPUSETS_V1=y` (required by `mica`'s `/system/etc/cgroups.json`), `CONFIG_IP_ADVANCED_ROUTER=y` / `CONFIG_IP_MULTIPLE_TABLES=y`, `CONFIG_INET_DIAG_DESTROY=y`, built-in `DUMMY`/`VETH`/`HIDRAW`/netfilter/iptables tables, `USB_DWC3_QCOM`/`UAS`/`USB_STORAGE`, and QEMU `virtio` + `PL011`. `CONFIG_MEMCG_V1` and `CONFIG_UCLAMP_TASK` remain disabled.

### Vendor Patch Highlights (`scripts/build_vendor_a16.py` & `scripts/patch_minigbm_msm.py`)

- Cuttlefish `libminigbm_gralloc.so` patched in `.rodata` (`komeda` → `msm`, `sun4i-drm` → `simpledrm`; `virtio_gpu` unchanged).
- Mesa `26.2.4` Freedreno+Softpipe GLES runtime (`libdrm.so`, `libEGL_mesa.so`, `libgallium_dri.so`, `libGLESv1_CM_mesa.so`, `libGLESv2_mesa.so`) and Turnip (`libvulkan_freedreno.so`).
- Software KeyMint (`vm_keymint`), Gatekeeper APEX, neutralized Trusty Gatekeeper/Weaver/Secretkeeper/`init.adbd-killer.rc`, gated `init.qti.kernel.rc` and BT AIDL rc.
- `precompiled_sepolicy` patched with `guest_graphics_memfd_policy` (`memfd_file { read write map getattr }` for `platform_app`, `priv_app`, `priv_app_36`).
- `build.prop` overrides: `ro.hardware.egl=mesa`, `ro.hardware.vulkan=freedreno`, `ro.hwui.use_vulkan=false`, `debug.renderengine.backend=skiaglthreaded`, `sys.use_memfd=true`, `ro.adb.secure=0`, `ro.vendor.adbd.unsafe=1`, `service.adb.tcp.port=5555`.
- `bootkit/hook.sh` masks `init.qti.ufs.rc`, `suspend_notification_service.rc`, `suspend_diagnostics.rc`, and stock `6.18` modules under `/vendor_dlkm/lib/modules` and `/system_dlkm/lib/modules`, and overlays `fstab.android-desktop` (guards `usb` and `nvme[1-9]`, skips absent `persist`/`modem`/`dsp`/`bluetooth` QTI partitions and already-mounted `userdata`).
- `bootkit/entries/*.conf` pass `androidboot.vendor.apex.com.android.hardware.keymint.strongbox.desktop=none` and `androidboot.vendor.apex.com.android.hardware.audio.desktop=none` to prevent the VINTF `IModule/bluetooth (@4)` conflict and StrongBox KeyMint lookups.

### Verified SHA-256 Checksums (`dist/SHA256SUMS`)

```text
7192ea7fc978a0685a0bb5caef5d9ecb5f5ba58e56688139e97aeb29d16a9d78  dist/gbos-zenbook-a16-17068098.img
badffc375415da4484c469bc5dd464039ca034c36497840cc27327c33347da06  dist/gbos-a16-bootkit.tar.gz
29cac627e3348e8f79288f358a81958f4e6663e34ac611cbd424a0cfdef4899c  build/linux-obj/arch/arm64/boot/Image
22c4fd666a69fb27cf0d2c9c1bf92e440cda10531fed4cb9ef66938e32d276a5  build/linux-obj/arch/arm64/boot/dts/qcom/glymur-asus-zenbook-a16-ux3607oa.dtb
3d56ab7948c2423650624982218d70735e33c7a686c0e389ab7a47105cd58ba2  build/initramfs-stage0.cpio.gz
14c1b8415376f8b872bd1a4dd711aad2ebd686f117a2f5f3700f5ad5657779af  build/mica-parts/vendor_a_patched.img
b4814801bfbfc45a28ffb8e7c018b9fdf960c172c1667100de76363130982189  build/super.img
```

---

## 4. Verification Status: QEMU ARM64 vs. Real Zenbook A16 Hardware

### Verified in Live ARM64 QEMU (`build/qemu-smoke8.log`, 180s software emulation, `-M virt,gic-version=3 -cpu cortex-a76 -smp 4 -m 4G`)

- **Kernel boot:** `Linux version 7.3.10-a16gbos1+-dirty #4 SMP PREEMPT Wed Dec 23 02:41:50 UTC 2026` booted cleanly with **0 kernel panics** and **0 reboot loops**.
- **Ashmem memfd shim:** `ashmem_test: OK size=65536 name=test_bitmap fid=2 prot=7->5`.
- **Dynamic partitions & storage:** All 6 `dmctl` linear devices (`system_a`, `vendor_a`, `product_a`, `system_ext_a`, `system_dlkm_a`, `vendor_dlkm_a`) created with `rc=0`; `GBOS_META` and `GBOS_DATA` mounted read/write ext4; `zram` swap enabled.
- **Bootkit masks & `fstab`:** Verified `init.qti.ufs.rc`, `suspend_notification_service.rc`, `suspend_diagnostics.rc`, stock `6.18` modules (`vendor_dlkm`/`system_dlkm`), and `fstab.android-desktop` overlay applied cleanly.
- **SELinux:** `SELinux: gbos_permissive: ignoring setenforce 1` kept SELinux permissive.
- **Blockers eliminated from smoke tests #6/#7 (all `0` occurrences in smoke test #8):**
  - `Unknown subsys name 'cpuset'` / `/sys/fs/cgroup/system/uid_0`: `0`
  - `NULL VINTF MANIFEST` / `Conflicting FqInstance`: `0`
  - `vendor-qti-testscripts`: `0`
  - `this_module section size`: `0`
  - `Skipping '/dev/block/by-name/{persist,modem_a,dsp_a,bluetooth_a}'`: `0`
- **Android 17 services started in smoke test #8:** `ueventd`, `apexd`, `servicemanager` (clean VINTF), `vold`, `keystore2`, KeyMint v5 (`TRUSTED_ENVIRONMENT`), Gatekeeper, and shared-secret negotiation all came up; `keystore2` registered `Keystore 2.0` and started waiting on `sys.boot_completed=1`.
- **Not reached within the 180s emulated QEMU window (not yet verified):** `netd`, `zygote`, `SystemServer`, `SurfaceFlinger`, `HwcComposer`, `BootAnimation`, `ActivityManager`, and `sys.boot_completed=1`.
- **Remaining non-fatal crash loop observed in QEMU #8:** `android.hardware.boot-service.android-desktop` (`vendor.boot-default`) repeatedly aborted with `failed to stat /dev/block/by-name/misc` / `Check failed: impl_.Init()` because this GPT image has no `misc` partition.

### Requires Real Zenbook A16 (`UX3607OA`) Hardware Testing

These subsystems cannot be exercised inside generic QEMU `virt` and are **unverified on device**:
- Adreno X2 (`msm`) DRM/KMS display, eDP backlight, Freedreno GLES, and Turnip Vulkan
- `ath12k` / `ath12k_wifi7` QCC2072 Wi-Fi 7 (also note `regulatory.db` is not staged — kernel logs `Direct firmware load for regulatory.db failed with error -2` if `wireless-regdb` is absent)
- QCC2072 Bluetooth (`btqca`)
- AudioReach / SoundWire / `WSA884x` speakers (`GLYMUR-A16.tplg`) and mics
- `asus_glymur_ec` fan/thermal/battery reporting, touchpad/keyboard HID (`i2c_hid_of`, `hid_asus`), camera (`qcom-camss`), video decode (`qcom-iris`), and suspend/resume

---

## 5. First-Boot Troubleshooting

- **Persistent logs:** Every boot creates `GBOS_ESP/gbos/logs/boot-N/` containing `stage0.log`, `stage0-dmesg.txt`, `hwdetect.txt`, and (once `post-fs-data` runs) `android-logcat.txt`. Mount `GBOS_ESP` on Linux/Windows to read them.
- **Edit behavior without rebuilding:** Edit `GBOS_ESP/gbos/gbos.cfg` directly on the FAT32 partition:
  - `GPU_MODE=softpipe` — safe-mode CPU rendering fallback
  - `VULKAN_DESKTOP=1` — experimental Turnip Vulkan HWUI/RenderEngine
  - `SHELL_AT=stage0` or `SHELL_AT=pre_android` — drop to interactive `busybox` shell
  - `DENSITY=240` — override `ro.sf.lcd_density`
  - `AUDIO_ENABLE=0` / `HWDETECT=0` / `ZRAM=0` — isolate driver issues
- **ADB over USB Ethernet:** `build.prop` enables `ro.adb.secure=0`, `ro.vendor.adbd.unsafe=1`, and `service.adb.tcp.port=5555`. Once networking is up (e.g., via USB-C Ethernet dongle), run `adb connect <laptop-ip>:5555`.
- **Audio bring-up:** `upstream/zenbook-a16-linux/tweaks/` is copied to `GBOS_ESP/gbos/tweaks/` alongside `GLYMUR-A16.tplg` in `GBOS_ESP/gbos/firmware/qcom/glymur/` for on-device mixer/UCM tuning.
- **No `misc` partition:** If `vendor.boot-default` (`android.hardware.boot-service.android-desktop`) causes unnecessary CPU churn in logcat on device, add a small `misc` partition/symlink or mask its `.rc` file from `bootkit/hook.sh`.

---

## 6. Optional: Swap in a LineageOS Desktop ARM64 GSI

To substitute a LineageOS desktop ARM64 GSI `system.img` while reusing the exact same Linux `7.3.10` kernel, DTB, firmware, `stage0`, `bootkit`, and `vendor_a_patched.img`:

```bash
cd /home/antigravity/zenbook-a16-gbos

# Rebuild super.img substituting your LineageOS system.img (keep vendor_a_patched.img)
python3 upstream/gbos-x86/usb/make_super.py \
  build/super.img \
  build/super.layout \
  system_a=/path/to/lineage-desktop-arm64-system.img \
  vendor_a=build/mica-parts/vendor_a_patched.img \
  product_a=build/mica-parts/product_a.img \
  system_ext_a=build/mica-parts/system_ext_a.img \
  system_dlkm_a=build/mica-parts/system_dlkm_a.img \
  vendor_dlkm_a=build/mica-parts/vendor_dlkm_a.img

# Reassemble dist/gbos-zenbook-a16-17068098.img and dist/gbos-a16-bootkit.tar.gz
python3 scripts/build_image.py
```

*(Ensure the GSI matches VNDK/API expectations of `mica`'s vendor.)*

---

## 7. Known Limitations

- **No Google on-device AI / Gemini Intelligence:** Hardware-backed key attestation (`StrongBox` / GSC) is unavailable.
- **Software-only KeyMint & Gatekeeper:** Uses Cuttlefish `vm_keymint` and non-secure Gatekeeper APEX.
- **SELinux is forced permissive (`gbos_permissive`):** Do **not** sign into sensitive/primary accounts or store secrets on this build.
- **No built-in OTA updates:** Kernel, DTB, bootkit, and `super.img` updates are performed manually by replacing files on `GBOS_ESP` or reflashing `GBOS_SUPER`.
- **Wi-Fi regulatory database (`regulatory.db`):** Not bundled; add `regulatory.db` + `regulatory.db.p7s` into `GBOS_ESP/gbos/firmware/` if `ath12k` restricts 5/6 GHz channels on real hardware.
- **No thermal HAL port:** `gbos-x86/thermal/` depends on AOSP-only `android/binder_interface_utils.h` and was skipped; fan control uses `asus_glymur_ec.fan_profile=2` on the kernel command line.
