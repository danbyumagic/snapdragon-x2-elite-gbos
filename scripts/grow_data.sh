#!/usr/bin/env bash
# Expand partition 4 (GBOS_DATA) to fill the remainder of the external SSD.
# Usage: sudo ./scripts/grow_data.sh /dev/sdX
set -euo pipefail

[[ $# -eq 1 ]] || { echo "Usage: sudo $0 /dev/sdX" >&2; exit 2; }
[[ $EUID -eq 0 ]] || { echo "error: run with sudo" >&2; exit 1; }

DEV="$1"
[[ -b "$DEV" ]] || { echo "error: $DEV is not a block device" >&2; exit 1; }

if [[ "$DEV" =~ [0-9]$ ]]; then
  P4="${DEV}p4"
else
  P4="${DEV}4"
fi

echo "Relocating backup GPT and expanding partition 4 on $DEV ..."
sgdisk -e "$DEV"
START_SECTOR=$(sgdisk -i 4 "$DEV" | awk '/First sector:/ {print $3}')
[[ -n "$START_SECTOR" ]] || { echo "error: could not read start sector of partition 4" >&2; exit 1; }

# Recreate p4 with same start sector, same GUID/name, extending to end of disk
PART_GUID=$(sgdisk -i 4 "$DEV" | awk '/Partition unique GUID:/ {print $4}')
TYPE_GUID=$(sgdisk -i 4 "$DEV" | awk '/Partition GUID code:/ {print $4}')
sgdisk -d 4 "$DEV"
sgdisk -n "4:${START_SECTOR}:0" -t "4:${TYPE_GUID}" -u "4:${PART_GUID}" -c "4:GBOS_DATA" "$DEV"
partprobe "$DEV" 2>/dev/null || sleep 2

echo "Checking and resizing ext4 filesystem on $P4 ..."
e2fsck -f -y "$P4"
resize2fs "$P4"
e2label "$P4" GBOS_DATA
echo "GBOS_DATA expanded successfully:"
lsblk -o NAME,SIZE,LABEL,PARTLABEL "$DEV"
