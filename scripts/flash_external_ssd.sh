#!/usr/bin/env bash
# Flash dist/gbos-zenbook-a16-17068098.img to a dedicated external USB-C NVMe SSD.
# Usage: sudo ./scripts/flash_external_ssd.sh /dev/sdX [IMAGE]
# NEVER targets the internal NVMe drive without explicit --i-know-what-im-doing.
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: sudo $0 /dev/sdX [path/to/gbos-zenbook-a16-17068098.img]" >&2
  exit 2
fi

DEV="$1"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMG="${2:-$ROOT/dist/gbos-zenbook-a16-17068098.img}"

[[ -b "$DEV" ]] || { echo "error: $DEV is not a block device" >&2; exit 1; }
[[ -f "$IMG" ]] || { echo "error: image not found: $IMG" >&2; exit 1; }
[[ $EUID -eq 0 ]] || { echo "error: run with sudo" >&2; exit 1; }

if [[ "$DEV" == *nvme0n1* && "${3:-}" != "--i-know-what-im-doing" ]]; then
  echo "REFUSING to write to $DEV (looks like an internal NVMe). Pass an external USB-C SSD (e.g. /dev/sda)." >&2
  exit 1
fi

lsblk -o NAME,SIZE,TRAN,MODEL,SERIAL,MOUNTPOINTS "$DEV"
echo
echo "WARNING: ALL DATA ON $DEV WILL BE ERASED!"
read -r -p "Type ERASE-$DEV to confirm: " confirm
[[ "$confirm" == "ERASE-$DEV" ]] || { echo "Aborted."; exit 1; }

# Unmount any mounted partitions on target
while read -r mp; do
  [[ -n "$mp" ]] && umount "$mp"
done < <(lsblk -ln -o MOUNTPOINT "$DEV" | grep -v '^$' || true)

echo "Writing $IMG -> $DEV ..."
dd if="$IMG" of="$DEV" bs=4M conv=fsync status=progress
sync

echo "Fixing backup GPT header to match actual SSD size..."
sgdisk -e "$DEV"
partprobe "$DEV" 2>/dev/null || true

echo "Done! Next, expand GBOS_DATA to fill the external SSD:"
echo "  sudo $ROOT/scripts/grow_data.sh $DEV"
