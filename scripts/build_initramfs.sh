#!/usr/bin/env bash
# Build build/initramfs-stage0.cpio.gz (ARM64 busybox + stage0_init.sh + ashmem_test + early A16 modules/firmware)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$ROOT/build/initramfs-root"
OUT="$ROOT/build/initramfs-stage0.cpio.gz"
BB="$ROOT/build/boot-tools/busybox/usr/bin/busybox"
KMOD_ROOT="$ROOT/build/kernel/modules"
FW_ROOT="$ROOT/build/firmware"
ASHMEM_TEST="$ROOT/build/boot-tools/ashmem_test"
PARTRESIZE="$ROOT/build/boot-tools/partresize"

[[ -f "$BB" ]] || { echo "error: missing $BB" >&2; exit 1; }
[[ -f "$ROOT/bootkit/stage0_init.sh" ]] || { echo "error: missing stage0_init.sh" >&2; exit 1; }

rm -rf "$STAGE"
mkdir -p "$STAGE"/{bin,sbin,usr/bin,usr/sbin,proc,sys,dev,tmp,run,gbos,new,lib/firmware,lib/modules}

# Install static aarch64 busybox and symlink applets
install -m 0755 "$BB" "$STAGE/bin/busybox"
for cmd in sh ash ls cp mv rm ln mkdir rmdir cat echo grep sed awk tr cut head tail sort uniq find \
           mount umount switch_root mdev losetup mknod chmod chown df dmesg sleep uname setsid \
           findfs readlink basename dirname wc touch sync mkswap swapon md5sum sha256sum vi less \
           clear ps kill modprobe insmod rmmod lsmod cat env printf test '[' true false id \
           date stat dd hexdump od realpath blockdev partprobe; do
  ln -sf /bin/busybox "$STAGE/bin/$cmd"
done
ln -sf /bin/busybox "$STAGE/sbin/mdev"
ln -sf /bin/busybox "$STAGE/sbin/switch_root"
ln -sf /bin/busybox "$STAGE/sbin/modprobe"
ln -sf /bin/busybox "$STAGE/sbin/insmod"
ln -sf /bin/busybox "$STAGE/sbin/losetup"
ln -sf /bin/busybox "$STAGE/sbin/findfs"

install -m 0755 "$ROOT/bootkit/stage0_init.sh" "$STAGE/init"
[[ -f "$ASHMEM_TEST" ]] && install -m 0755 "$ASHMEM_TEST" "$STAGE/bin/ashmem_test"
[[ -f "$PARTRESIZE" ]] && install -m 0755 "$PARTRESIZE" "$STAGE/bin/partresize"

# Include early boot A16 GPU/ADSP/USB/HID modules (full tree stays on GBOS_ESP/gbos/modules/)
KREL=""
if [[ -d "$KMOD_ROOT/lib/modules" ]]; then
  KREL=$(ls "$KMOD_ROOT/lib/modules" | head -n 1 || true)
fi
if [[ -n "$KREL" && -d "$KMOD_ROOT/lib/modules/$KREL" ]]; then
  echo "Staging early modules metadata for $KREL ..."
  DST_M="$STAGE/lib/modules/$KREL"
  mkdir -p "$DST_M"
  cp -a "$KMOD_ROOT/lib/modules/$KREL"/modules.* "$DST_M/" 2>/dev/null || true
  # Copy early modules needed before GBOS_ESP or for early display/keyboard
  python3 - "$KMOD_ROOT/lib/modules/$KREL" "$DST_M" <<'PY'
import os, shutil, sys
from pathlib import Path

src = Path(sys.argv[1])
dst = Path(sys.argv[2])
dep_file = src / 'modules.dep'
if not dep_file.is_file():
    sys.exit(0)
deps = {}
for line in dep_file.read_text().splitlines():
    if ':' not in line:
        continue
    mod, rest = line.split(':', 1)
    deps[mod.strip()] = rest.split()

want_substrs = [
    # Core regulators / HWSpinlock / SMP2P / DMA / power sequencing (required by NVMe, I2C, SMEM, DSPs)
    'fixed.ko', 'gpio-regulator', 'qcom_hwspinlock', 'smp2p.ko',
    'gpi.ko', 'bam_dma', 'pwrseq-pcie-m2', 'pwrseq_simple',
    'socinfo.ko', 'qcom_stats', 'qcomtee', 'efi-pstore',
    # SPMI / PMIC / regulators / pinctrl (required for Glymur USB-C eUSB2 repeaters & VBUS)
    'spmi.ko', 'spmi-pmic-arb', 'qcom-spmi-pmic', 'pinctrl-spmi-',
    'clk-spmi-pmic-div', 'qcom_spmi-regulator', 'qcom_usb_vbus-regulator',
    'nvmem_qcom-spmi-sdam', 'qcom_pmic_tcpm', 'leds-qcom-lpg',
    'pm8941-pwrkey', 'qcom-pon', 'rtc-pm8xxx', 'rtc-qcom-glink',
    # USB-C / USB-A PHYs, repeaters, host controllers, storage
    'phy-qcom-eusb2-repeater', 'phy-snps-eusb2', 'phy-nxp-ptn3222', 'phy-qcom-m31-eusb2',
    'phy-qcom-qmp', 'phy-qcom-edp', 'onboard_usb_dev', 'typec_displayport',
    'dwc3', 'xhci', 'uas.ko', 'usb-storage.ko',
    # GLINK / UCSI / remoteproc / FixItFoundry pre-root DSP policy (wsa884x + pd_mapper + q6v5_pas + LPASS)
    'qcom_glink', 'pmic_glink', 'ucsi_glink', 'qcom_battmgr', 'qcom_q6v5',
    'qcom_pd_mapper', 'qrtr.ko', 'qrtr-smd', 'snd-soc-wsa884x',
    'soundwire-qcom', 'pinctrl-sm8650-lpass-lpi',
    'snd-soc-lpass-wsa-macro', 'snd-soc-lpass-va-macro', 'snd-soc-lpass-macro-common',
    'q6prm-clocks', 'q6apm-dai', 'q6apm-lpass-dais', 'snd-soc-x1e80100',
    'gpio-shared-proxy', 'reset-gpio', 'reset-qcom-pdc',
    # Display / GPU / Glymur clocks / Samsung OLED panel
    'dispcc-glymur', 'gpucc-glymur', 'panel-samsung-atna33xc20', 'panel-edp',
    'simpledrm', 'msm.ko', 'backlight.ko',
    # Input / lid switch / HID / LEDs / EC / zram
    'i2c-hid', 'hid-generic', 'hid-multitouch', 'hid-asus',
    'gpio_keys', 'leds-gpio', 'asus-glymur', 'ec_asus_glymur', 'zram.ko',
]
selected = set()
def add(m):
    if m in selected:
        return
    selected.add(m)
    for d in deps.get(m, []):
        add(d)

for m in deps:
    base = os.path.basename(m)
    if any(w in base for w in want_substrs):
        add(m)

copied = 0
for m in sorted(selected):
    sp = src / m
    dp = dst / m
    if sp.is_file():
        dp.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(sp, dp)
        copied += 1
print(f'Copied {copied} early kernel modules into initramfs (with deps).')
PY
fi

# Include minimal GPU + ADSP/CDSP firmware in initramfs so pre-root DSP startup
# (matching FixItFoundry dsp-policy.sh) and early msm probe succeed before root mount.
for fw in \
  qcom/gen80100_sqe.fw \
  qcom/gen80100_gmu.bin \
  qcom/glymur/ASUSTeK/UX3607OA/qcadsp8480.mbn \
  qcom/glymur/ASUSTeK/UX3607OA/adsp_dtbs.elf \
  qcom/glymur/ASUSTeK/UX3607OA/qccdsp8480.mbn \
  qcom/glymur/ASUSTeK/UX3607OA/cdsp_dtbs.elf \
  qcom/glymur/ASUSTeK/UX3607OA/adspr.jsn \
  qcom/glymur/ASUSTeK/UX3607OA/adsps.jsn \
  qcom/glymur/ASUSTeK/UX3607OA/adspua.jsn; do
  if [[ -f "$FW_ROOT/$fw" ]]; then
    install -Dm644 "$FW_ROOT/$fw" "$STAGE/lib/firmware/$fw"
  fi
done

echo "Packing $OUT ..."
(cd "$STAGE" && find . -print0 | cpio --null -o --format=newc --owner=0:0 2>/dev/null | gzip -9 > "$OUT")
ls -lh "$OUT"
