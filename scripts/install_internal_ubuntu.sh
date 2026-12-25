#!/usr/bin/env bash
# Single-partition internal NVMe installer for Googlebook OS on ASUS Zenbook A16 (UX3607OA)
#
# Run from Ubuntu on the Zenbook A16 with your working Googlebook OS external SSD plugged in.
# Places all OS files (kernel, DTB, initramfs, modules, firmware, super.img, metadata.img,
# sparse userdata.img) inside a single /gbos directory on your existing Ubuntu ext4 partition
# (or any mounted ext4 partition) and adds a clean GRUB menu entry without touching your
# partition table or Windows Boot Manager.
#
# Usage:
#   sudo bash install_internal_ubuntu.sh [OPTIONS]
#
# Options:
#   --target-dir DIR       Install directory (default: /gbos)
#   --userdata-size SIZE   Max cap for sparse userdata.img (default: 128G)
#   --initramfs FILE       Path to updated initramfs-stage0.cpio.gz with loop-boot support
#   --migrate-data         Copy existing /data contents from external GBOS_DATA into userdata.img
#   --update-boot-only     Only update kernel/DTB/initramfs/modules/hook/firmware + GRUB (keep super/data)
#   --dry-run              Show what would be done without modifying anything
#   --uninstall            Remove /gbos and the GRUB entry, then run update-grub
#   --yes                  Skip interactive confirmation prompt
#
set -euo pipefail

TARGET_DIR="/gbos"
USERDATA_SIZE="128G"
INITRAMFS_OVERRIDE=""
MIGRATE_DATA=0
UPDATE_BOOT_ONLY=0
DRY_RUN=0
UNINSTALL=0
AUTO_YES=0
GRUB_DROPIN="/etc/grub.d/42_googlebook_os"

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "WARNING: $*" >&2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-dir)       TARGET_DIR="$2"; shift 2 ;;
    --userdata-size)    USERDATA_SIZE="$2"; shift 2 ;;
    --initramfs)        INITRAMFS_OVERRIDE="$2"; shift 2 ;;
    --migrate-data)     MIGRATE_DATA=1; shift ;;
    --update-boot-only) UPDATE_BOOT_ONLY=1; shift ;;
    --dry-run)          DRY_RUN=1; shift ;;
    --uninstall)        UNINSTALL=1; shift ;;
    --yes|-y)           AUTO_YES=1; shift ;;
    -h|--help)
      sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "Please run with sudo: sudo bash $0 $*"

if [[ "$UNINSTALL" -eq 1 ]]; then
  echo "This will PERMANENTLY delete:"
  echo "  - $TARGET_DIR (including userdata.img and all Googlebook OS apps/files)"
  echo "  - $GRUB_DROPIN"
  if [[ "$AUTO_YES" -ne 1 ]]; then
    read -r -p "Proceed with uninstall? [y/N] " ans
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]] || { echo "Aborted."; exit 0; }
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] Would remove $TARGET_DIR, $GRUB_DROPIN, and run update-grub"
    exit 0
  fi
  rm -rf "$TARGET_DIR" "$GRUB_DROPIN"
  if command -v update-grub >/dev/null 2>&1; then
    update-grub
  elif command -v grub-mkconfig >/dev/null 2>&1; then
    grub-mkconfig -o /boot/grub/grub.cfg
  fi
  info "Googlebook OS uninstalled cleanly."
  exit 0
fi

for tool in findmnt blkid mkfs.ext4 dd truncate zcat cpio; do
  command -v "$tool" >/dev/null 2>&1 || die "Required tool '$tool' not found."
done
if [[ "$MIGRATE_DATA" -eq 1 ]]; then
  command -v rsync >/dev/null 2>&1 || die "Required tool 'rsync' not found (install with: sudo apt install rsync)."
fi

# Resolve target directory's parent filesystem info
TARGET_DIR="${TARGET_DIR%/}"
[[ -n "$TARGET_DIR" && "$TARGET_DIR" != "/" ]] || die "Refusing to use '/' as --target-dir."
PARENT_CHECK="$TARGET_DIR"
while [[ ! -e "$PARENT_CHECK" ]]; do
  PARENT_CHECK="$(dirname "$PARENT_CHECK")"
done

FS_DEV=$(findmnt -no SOURCE -T "$PARENT_CHECK")
FS_MNT=$(findmnt -no TARGET -T "$PARENT_CHECK")
FS_TYPE=$(findmnt -no FSTYPE -T "$PARENT_CHECK")
FS_UUID=$(blkid -s UUID -o value "$FS_DEV" || true)
[[ -n "$FS_UUID" ]] || die "Could not determine filesystem UUID for $FS_DEV ($PARENT_CHECK)."

if [[ "$FS_TYPE" != "ext4" ]]; then
  warn "Target filesystem ($FS_DEV) is '$FS_TYPE' rather than 'ext4'. stage0 supports ext4 best."
fi

# Compute path relative to the target partition's mountpoint
if [[ "$FS_MNT" == "/" ]]; then
  REL_DIR="$TARGET_DIR"
else
  REL_DIR="${TARGET_DIR#"$FS_MNT"}"
  [[ "$REL_DIR" == /* ]] || REL_DIR="/$REL_DIR"
fi

# Check free space on target filesystem (need >= 6 GiB for super.img + boot files + headroom)
AVAIL_KB=$(df -Pk "$PARENT_CHECK" | awk 'NR==2{print $4}')
AVAIL_GB=$((AVAIL_KB / 1024 / 1024))
if [[ "$UPDATE_BOOT_ONLY" -eq 0 && "$AVAIL_KB" -lt 6291456 ]]; then
  die "Only ${AVAIL_GB} GiB free on $FS_MNT; need at least 6 GiB free."
fi

# Locate external Googlebook OS SSD partitions by GPT PARTLABEL
find_part_by_label() {
  local want="$1"
  local dev=""
  dev=$(blkid -t "PARTLABEL=$want" -o device 2>/dev/null | head -n 1 || true)
  if [[ -z "$dev" ]]; then
    dev=$(blkid -t "LABEL=$want" -o device 2>/dev/null | head -n 1 || true)
  fi
  echo "$dev"
}

ESP_DEV=$(find_part_by_label GBOS_ESP)
SUPER_DEV=$(find_part_by_label GBOS_SUPER)
DATA_DEV=$(find_part_by_label GBOS_DATA)

[[ -n "$ESP_DEV" ]] || die "Could not find GBOS_ESP partition. Is your Googlebook OS external SSD plugged in?"
if [[ "$UPDATE_BOOT_ONLY" -eq 0 && ! -f "$TARGET_DIR/super.img" ]]; then
  [[ -n "$SUPER_DEV" ]] || die "Could not find GBOS_SUPER partition on external SSD."
fi
if [[ "$MIGRATE_DATA" -eq 1 ]]; then
  [[ -n "$DATA_DEV" ]] || die "--migrate-data requested, but GBOS_DATA partition was not found."
fi

# Mount GBOS_ESP temporarily (read-only) if not already mounted
ESP_MNT=$(findmnt -no TARGET "$ESP_DEV" 2>/dev/null | head -n 1 || true)
ESP_TEMP_MNT=""
DATA_TEMP_MNT=""
LOOP_DATA_MNT=""
cleanup() {
  set +e
  [[ -n "$LOOP_DATA_MNT" ]] && umount "$LOOP_DATA_MNT" 2>/dev/null && rmdir "$LOOP_DATA_MNT" 2>/dev/null
  [[ -n "$DATA_TEMP_MNT" ]] && umount "$DATA_TEMP_MNT" 2>/dev/null && rmdir "$DATA_TEMP_MNT" 2>/dev/null
  [[ -n "$ESP_TEMP_MNT" ]] && umount "$ESP_TEMP_MNT" 2>/dev/null && rmdir "$ESP_TEMP_MNT" 2>/dev/null
}
trap cleanup EXIT

if [[ -z "$ESP_MNT" ]]; then
  ESP_TEMP_MNT=$(mktemp -d /tmp/gbos-esp.XXXXXX)
  mount -o ro "$ESP_DEV" "$ESP_TEMP_MNT"
  ESP_MNT="$ESP_TEMP_MNT"
fi

# Pick initramfs source: explicit --initramfs, else auto-check ~/Downloads, else GBOS_ESP
INITRAMFS_SRC=""
if [[ -n "$INITRAMFS_OVERRIDE" ]]; then
  [[ -f "$INITRAMFS_OVERRIDE" ]] || die "Specified --initramfs not found: $INITRAMFS_OVERRIDE"
  INITRAMFS_SRC="$INITRAMFS_OVERRIDE"
else
  SUDO_HOME=""
  if [[ -n "${SUDO_USER:-}" ]]; then
    SUDO_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)
  fi
  for cand in \
    "${SUDO_HOME:+$SUDO_HOME/Downloads/initramfs-stage0.cpio.gz}" \
    "$(pwd)/initramfs-stage0.cpio.gz" \
    "$ESP_MNT/initramfs-stage0.cpio.gz"; do
    [[ -n "$cand" && -f "$cand" ]] || continue
    if zcat "$cand" 2>/dev/null | cpio -i --to-stdout init ./init 2>/dev/null | grep -q 'gbos\.root'; then
      INITRAMFS_SRC="$cand"
      break
    fi
  done
fi

if [[ -z "$INITRAMFS_SRC" ]]; then
  die "No loop-boot-capable initramfs-stage0.cpio.gz found!
Please download the latest initramfs-stage0.cpio.gz from your Google Drive folder
to ~/Downloads/initramfs-stage0.cpio.gz (or pass --initramfs /path/to/initramfs-stage0.cpio.gz)."
fi

# Verify the chosen initramfs actually supports gbos.root loop-image mode
if ! zcat "$INITRAMFS_SRC" 2>/dev/null | cpio -i --to-stdout init ./init 2>/dev/null | grep -q 'gbos\.root'; then
  die "Initramfs $INITRAMFS_SRC does not contain single-partition loop-boot support (gbos.root).
Please download the latest initramfs-stage0.cpio.gz from Google Drive."
fi

# Verify required files on GBOS_ESP
for req in Image glymur-asus-zenbook-a16-ux3607oa.dtb gbos/modules.erofs gbos/hook.sh gbos/gbos.cfg gbos/super.layout; do
  [[ -f "$ESP_MNT/$req" ]] || die "Missing $ESP_MNT/$req on external SSD."
done
[[ -d "$ESP_MNT/gbos/firmware" ]] || die "Missing $ESP_MNT/gbos/firmware on external SSD."

CMDLINE_COMMON="console=tty0 clk_ignore_unused pd_ignore_unused asus_glymur_ec.fan_profile=2 enforcing=0 gbos_permissive androidboot.hardware=android-desktop androidboot.hardware.platform=android-desktop androidboot.slot_suffix=_a androidboot.verifiedbootstate=orange androidboot.selinux=permissive androidboot.vendor.apex.com.android.hardware.keymint.strongbox.desktop=none androidboot.vendor.apex.com.android.hardware.audio.desktop=none firmware_class.path=/postinstall/gbos/firmware gbos.root=UUID=${FS_UUID} gbos.dir=${REL_DIR}"

echo "================================================================"
echo " Googlebook OS — Single-Partition Internal NVMe Installer"
echo "================================================================"
echo " External SSD ESP:     $ESP_DEV (mounted at $ESP_MNT)"
[[ -n "$SUPER_DEV" ]] && echo " External SSD SUPER:   $SUPER_DEV"
[[ "$MIGRATE_DATA" -eq 1 ]] && echo " External SSD DATA:    $DATA_DEV (will migrate /data)"
echo " Initramfs source:     $INITRAMFS_SRC"
echo " Target partition:     $FS_DEV ($FS_TYPE, UUID=$FS_UUID, ${AVAIL_GB} GiB free)"
echo " Target directory:     $TARGET_DIR (partition-relative: $REL_DIR)"
if [[ "$UPDATE_BOOT_ONLY" -eq 1 ]]; then
  echo " Mode:                 UPDATE BOOT FILES ONLY (keeps existing super.img & userdata.img)"
else
  echo " Sparse userdata cap:  $USERDATA_SIZE (starts ~100 MB on disk, grows as needed)"
fi
echo " GRUB drop-in:         $GRUB_DROPIN (existing Ubuntu & Windows entries untouched)"
echo "================================================================"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[dry-run] Preflight checks PASSED. No files or GRUB config were modified."
  exit 0
fi

if [[ "$AUTO_YES" -ne 1 ]]; then
  read -r -p "Proceed with installation? [y/N] " ans
  [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]] || { echo "Aborted."; exit 0; }
fi

mkdir -p "$TARGET_DIR/logs"

info "Copying kernel, DTB, initramfs, modules, hook, config, and firmware -> $TARGET_DIR ..."
cp -f "$ESP_MNT/Image" "$TARGET_DIR/Image"
cp -f "$ESP_MNT/glymur-asus-zenbook-a16-ux3607oa.dtb" "$TARGET_DIR/glymur-asus-zenbook-a16-ux3607oa.dtb"
cp -f "$INITRAMFS_SRC" "$TARGET_DIR/initramfs-stage0.cpio.gz"
cp -f "$ESP_MNT/gbos/modules.erofs" "$TARGET_DIR/modules.erofs"
cp -f "$ESP_MNT/gbos/hook.sh" "$TARGET_DIR/hook.sh"
chmod 0755 "$TARGET_DIR/hook.sh"
cp -f "$ESP_MNT/gbos/super.layout" "$TARGET_DIR/super.layout"
if [[ ! -f "$TARGET_DIR/gbos.cfg" ]]; then
  cp -f "$ESP_MNT/gbos/gbos.cfg" "$TARGET_DIR/gbos.cfg"
else
  info "Keeping existing $TARGET_DIR/gbos.cfg"
fi
rm -rf "$TARGET_DIR/firmware"
cp -a "$ESP_MNT/gbos/firmware" "$TARGET_DIR/firmware"
if [[ -d "$ESP_MNT/gbos/tweaks" ]]; then
  rm -rf "$TARGET_DIR/tweaks"
  cp -a "$ESP_MNT/gbos/tweaks" "$TARGET_DIR/tweaks"
fi

# Copy Bluetooth bridge + Cuttlefish BT AIDL HAL (from external SSD, ~/Downloads, or cwd)
SUDO_HOME_BT=""
if [[ -n "${SUDO_USER:-}" ]]; then
  SUDO_HOME_BT=$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)
fi
for btbin in bt_hci_bridge android.hardware.bluetooth-service.cuttlefish; do
  if [[ -f "$ESP_MNT/gbos/$btbin" ]]; then
    cp -f "$ESP_MNT/gbos/$btbin" "$TARGET_DIR/$btbin"
    chmod 0755 "$TARGET_DIR/$btbin"
    info "Copied $btbin from $ESP_MNT/gbos/$btbin -> $TARGET_DIR/$btbin"
  elif [[ -n "$SUDO_HOME_BT" && -f "$SUDO_HOME_BT/Downloads/$btbin" ]]; then
    cp -f "$SUDO_HOME_BT/Downloads/$btbin" "$TARGET_DIR/$btbin"
    chmod 0755 "$TARGET_DIR/$btbin"
    info "Copied $btbin from $SUDO_HOME_BT/Downloads/$btbin -> $TARGET_DIR/$btbin"
  elif [[ -f "$(pwd)/$btbin" ]]; then
    cp -f "$(pwd)/$btbin" "$TARGET_DIR/$btbin"
    chmod 0755 "$TARGET_DIR/$btbin"
    info "Copied $btbin from $(pwd)/$btbin -> $TARGET_DIR/$btbin"
  else
    warn "Optional Bluetooth binary '$btbin' not found on external SSD, ~/Downloads, or current directory (Bluetooth will be disabled until copied to $TARGET_DIR/)."
  fi
done

if [[ "$UPDATE_BOOT_ONLY" -eq 0 ]]; then
  info "Copying super.img from $SUPER_DEV (~3.6 GiB) ..."
  dd if="$SUPER_DEV" of="$TARGET_DIR/super.img" bs=4M status=progress conv=fsync

  if [[ ! -f "$TARGET_DIR/metadata.img" ]]; then
    info "Creating 64 MiB ext4 metadata.img ..."
    truncate -s 64M "$TARGET_DIR/metadata.img"
    mkfs.ext4 -q -F -L GBOS_META "$TARGET_DIR/metadata.img"
  else
    info "Keeping existing $TARGET_DIR/metadata.img"
  fi

  if [[ ! -f "$TARGET_DIR/userdata.img" ]]; then
    info "Creating sparse $USERDATA_SIZE ext4 userdata.img ..."
    truncate -s "$USERDATA_SIZE" "$TARGET_DIR/userdata.img"
    mkfs.ext4 -q -F -L GBOS_DATA "$TARGET_DIR/userdata.img"
    if [[ "$MIGRATE_DATA" -eq 1 ]]; then
      info "Migrating existing /data from $DATA_DEV into $TARGET_DIR/userdata.img ..."
      DATA_TEMP_MNT=$(mktemp -d /tmp/gbos-olddata.XXXXXX)
      LOOP_DATA_MNT=$(mktemp -d /tmp/gbos-newdata.XXXXXX)
      mount -o ro "$DATA_DEV" "$DATA_TEMP_MNT"
      mount -o loop,discard "$TARGET_DIR/userdata.img" "$LOOP_DATA_MNT"
      rsync -aHAX --numeric-ids --info=progress2 "$DATA_TEMP_MNT/" "$LOOP_DATA_MNT/"
      sync
      umount "$LOOP_DATA_MNT" && rmdir "$LOOP_DATA_MNT"; LOOP_DATA_MNT=""
      umount "$DATA_TEMP_MNT" && rmdir "$DATA_TEMP_MNT"; DATA_TEMP_MNT=""
    fi
  else
    info "Keeping existing $TARGET_DIR/userdata.img"
  fi
fi

info "Writing GRUB menu entry -> $GRUB_DROPIN ..."
cat > "$GRUB_DROPIN" <<EOF
#!/bin/sh
exec tail -n +3 \$0
# Googlebook OS (ASUS Zenbook A16 UX3607OA) — single-partition loop-image boot
menuentry "Googlebook OS (Zenbook A16)" --class android --class os {
    insmod gzio
    insmod part_gpt
    insmod ext2
    search --no-floppy --fs-uuid --set=root ${FS_UUID}
    linux      ${REL_DIR}/Image ${CMDLINE_COMMON}
    initrd     ${REL_DIR}/initramfs-stage0.cpio.gz
    devicetree ${REL_DIR}/glymur-asus-zenbook-a16-ux3607oa.dtb
}

menuentry "Googlebook OS (Zenbook A16 - Recovery Shell)" --class android --class os {
    insmod gzio
    insmod part_gpt
    insmod ext2
    search --no-floppy --fs-uuid --set=root ${FS_UUID}
    linux      ${REL_DIR}/Image ${CMDLINE_COMMON} gbos.shell=pre_android gbos.debug=1
    initrd     ${REL_DIR}/initramfs-stage0.cpio.gz
    devicetree ${REL_DIR}/glymur-asus-zenbook-a16-ux3607oa.dtb
}
EOF
chmod 0755 "$GRUB_DROPIN"

info "Updating GRUB configuration ..."
if command -v update-grub >/dev/null 2>&1; then
  update-grub
elif command -v grub-mkconfig >/dev/null 2>&1; then
  grub-mkconfig -o /boot/grub/grub.cfg
else
  warn "Neither update-grub nor grub-mkconfig found! Please regenerate grub.cfg manually."
fi

sync
echo ""
echo "================================================================"
echo " Done! Googlebook OS is installed in $TARGET_DIR"
echo " Disk space actually used right now: $(du -sh "$TARGET_DIR" | awk '{print $1}')"
echo "================================================================"
echo " Next steps:"
echo "  1. Unplug the external SSD (optional, but recommended for your first internal test)."
echo "  2. Reboot and select 'Googlebook OS (Zenbook A16)' in GRUB."
echo "  3. Boot logs will be saved in $TARGET_DIR/logs/boot-N/"
echo ""
echo " To update boot files later:  sudo bash $0 --update-boot-only"
echo " To uninstall completely:     sudo bash $0 --uninstall"
