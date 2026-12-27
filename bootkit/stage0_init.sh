#!/bin/sh
# ARM64 stage0 init for Googlebook OS (mica 17068098) on ASUS Zenbook A16 (UX3607OA)
# Runs as PID 1 from initramfs-stage0.cpio.gz using static aarch64 busybox.
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t tmpfs -o mode=0755 tmpfs /dev
# Create essential device nodes BEFORE any redirect so /dev/null is never created as a regular file.
mknod -m 600 /dev/console c 5 1
mknod -m 600 /dev/kmsg c 1 11
mknod -m 666 /dev/null c 1 3
mknod -m 620 /dev/tty0 c 4 0
mknod -m 620 /dev/tty1 c 4 1
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mkdir -p -m 0755 /dev/pts /dev/shm /dev/socket /dev/block /dev/block/by-name /dev/dri /dev/dm-user /dev/mapper /dev/input /dev/snd /dev/bus/usb
mkdir -p /tmp /gbos /new /run
mknod -m 660 /dev/loop-control c 10 237 2>/dev/null || true
mknod -m 600 /dev/mapper/control c 10 236 2>/dev/null || true
mknod -m 600 /dev/device-mapper c 10 236 2>/dev/null || true
mdev -s 2>/dev/null || true
mount -t devpts devpts /dev/pts -o mode=0620,ptmxmode=0666 2>/dev/null || true
mount -t tmpfs tmpfs /tmp
mount -t tmpfs tmpfs /run
[ -e /dev/kmsg ] && echo "gbos-stage0: starting (kernel $(uname -r))" > /dev/kmsg

# Capture pstore crash logs if mounted
if [ -d /sys/fs/pstore ]; then
  mount -t pstore pstore /sys/fs/pstore 2>/dev/null || true
fi

CMDLINE=$(cat /proc/cmdline 2>/dev/null || true)
arg_val() {
  for _t in $CMDLINE; do
    case "$_t" in "$1="*) echo "${_t#*=}"; return 0;; esac
  done
  return 1
}

LOG_FILE=/tmp/stage0.log
log() {
  echo "gbos-stage0: $*"
  echo "gbos-stage0: $*" >> "$LOG_FILE"
  [ -e /dev/kmsg ] && echo "gbos-stage0: $*" > /dev/kmsg
}

shell() {
  log "DROPPING TO SHELL: $*"
  echo "Type 'exit' to continue boot."
  if [ -c /dev/console ]; then
    setsid sh -c 'exec sh </dev/console >/dev/console 2>&1' 2>/dev/null || sh
  else
    sh
  fi
}

fail() {
  log "FATAL: $*"
  [ -n "${L:-}" ] && [ -d "$L" ] && { dmesg > "$L/stage0-fatal-dmesg.txt" 2>/dev/null; cp "$LOG_FILE" "$L/" 2>/dev/null; sync; }
  shell "$*"
}

# Run ashmem memfd ioctl self-test if bundled
if [ -x /bin/ashmem_test ]; then
  /bin/ashmem_test >> "$LOG_FILE" 2>&1 && log "ashmem_test: PASS" || log "ashmem_test: FAIL"
  cat "$LOG_FILE" | grep ashmem_test | while read -r _line; do [ -e /dev/kmsg ] && echo "$_line" > /dev/kmsg; done
fi

# Initial firmware path in initramfs (for early DSP/GPU/USB/display probes)
FWP=/sys/module/firmware_class/parameters/path
[ -w "$FWP" ] && echo -n /lib/firmware > "$FWP"

# Populate /dev nodes
mdev -s 2>/dev/null || true

# Load early A16 regulator/hwspinlock/DMA/SPMI/PMIC/USB/PHY/HID modules BEFORE DSP startup and root scan.
# Deliberately defer msm/display and qcom_q6v5_pas until the ordered steps below.
KREL=$(uname -r)
for _m in fixed gpio_regulator qcom_hwspinlock qcom_smem smp2p gpi bam_dma \
          pwrseq_simple pwrseq_pcie_m2 qcom_aoss efi_pstore \
          spmi spmi_pmic_arb qcom_spmi_pmic pinctrl_spmi_gpio pinctrl_spmi_mpp \
          clk_spmi_pmic_div qcom_spmi_regulator qcom_usb_vbus_regulator \
          qcom_glink_smem pmic_glink pmic_glink_altmode ucsi_glink typec_displayport \
          phy_qcom_eusb2_repeater phy_qcom_m31_eusb2 phy_snps_eusb2 phy_nxp_ptn3222 \
          phy_qcom_qmp_combo phy_qcom_qmp_usbc phy_qcom_qmp_usb phy_qcom_qmp_pcie onboard_usb_dev \
          i2c_hid_of hid_generic hid_asus gpio_keys leds_gpio asus_glymur_ec zram; do
  if [ -d "/lib/modules/$KREL" ]; then
    modprobe "$_m" 2>/dev/null && log "early modprobe $_m OK" || true
  fi
done
# Coldplug remaining non-display, non-remoteproc modalias in initramfs
if [ -d "/lib/modules/$KREL" ]; then
  for _ma in $(find /sys/devices -name modalias -exec cat {} + 2>/dev/null | sort -u); do
    case "$_ma" in *msm*|*mdss*|*adreno*|*dispcc*|*gpucc*|*atna33xc20*|*pas*|*remoteproc*|*ath12k*) continue;; esac
    modprobe "$_ma" 2>/dev/null || true
  done
fi
mdev -s 2>/dev/null || true

# Pre-root DSP startup (aligned with FixItFoundry dsp-policy.sh: pre-root-v1):
# Register speaker codec + PD mapper BEFORE starting ADSP/CDSP/SoCCP, and wait
# until all three remoteprocs are ready BEFORE mounting root or loading msm/ath12k.
if [ -d "/lib/modules/$KREL" ] && [ "$(arg_val gbos.dsp || true)" != "off" ] \
   && [ -f /lib/firmware/qcom/glymur/ASUSTeK/UX3607OA/qcadsp8480.mbn ]; then
  for _m in gpio_shared_proxy reset_gpio reset_qcom_pdc snd_soc_wsa884x \
            qrtr qrtr_smd qcom_pd_mapper qcom_q6v5_pas; do
    modprobe "$_m" 2>/dev/null && log "pre-root dsp modprobe $_m OK" || true
  done
  _rp_i=0
  _rp_ok=0
  while [ $_rp_i -lt 75 ]; do
    _adsp=0; _cdsp=0; _soccp=0
    for _r in /sys/class/remoteproc/remoteproc*; do
      [ -r "$_r/name" ] && [ -r "$_r/state" ] || continue
      _rn=$(cat "$_r/name" 2>/dev/null || true)
      _rs=$(cat "$_r/state" 2>/dev/null || true)
      case "$_rn:$_rs" in
        adsp:running) _adsp=1 ;;
        cdsp:running) _cdsp=1 ;;
        soccp:attached|soccp:running) _soccp=1 ;;
      esac
    done
    if [ "$_adsp$_cdsp$_soccp" = "111" ]; then
      _rp_ok=1
      break
    fi
    sleep 0.2
    _rp_i=$((_rp_i + 1))
  done
  _rp_states=""
  for _r in /sys/class/remoteproc/remoteproc*; do
    [ -r "$_r/name" ] && [ -r "$_r/state" ] || continue
    _rp_states="${_rp_states:+$_rp_states, }$(cat "$_r/name")=$(cat "$_r/state")"
  done
  if [ "$_rp_ok" = 1 ]; then
    log "pre-root dsp ready after $((_rp_i * 200))ms: ${_rp_states}"
  else
    log "pre-root dsp timeout after 15s (states: ${_rp_states:-none}); continuing boot"
  fi
  sleep 0.3
  mdev -s 2>/dev/null || true
fi

# Defaults (overridden by gbos.cfg and kernel cmdline)
GPU_MODE=freedreno
VULKAN_DESKTOP=0
SHELL_AT=none
DENSITY=
HWDETECT=1
AUDIO_ENABLE=1
ZRAM=50%
ZRAM_ALGO=lz4
EXTRA_SLEEP=0
DEBUG_LOGS=1

# Helper: find a partition device by GPT PARTNAME or filesystem label
find_part_dev() {
  _want="$1"
  # 1. Exact GPT PARTNAME match via sysfs uevent (fast, reliable)
  for _u in /sys/class/block/*/uevent; do
    [ -f "$_u" ] || continue
    if grep -qx "PARTNAME=$_want" "$_u" 2>/dev/null; then
      _b=${_u%/uevent}; _b=${_b##*/}
      [ -b "/dev/$_b" ] && { echo "/dev/$_b"; return 0; }
    fi
  done
  # 2. Fallback: ext4/vfat label via findfs
  _p=$(findfs "LABEL=$_want" 2>/dev/null || true)
  if [ -n "$_p" ] && [ -b "$_p" ]; then
    echo "$_p"; return 0
  fi
  return 1
}

# Helper: resolve a gbos.root= specification (UUID=..., LABEL=..., PARTNAME=..., or /dev/...)
resolve_root_dev() {
  _spec="$1"
  case "$_spec" in
    /dev/*)
      [ -b "$_spec" ] && { echo "$_spec"; return 0; }
      ;;
    PARTNAME=*)
      find_part_dev "${_spec#PARTNAME=}" && return 0
      ;;
    UUID=*|LABEL=*)
      _p=$(findfs "$_spec" 2>/dev/null || true)
      [ -n "$_p" ] && [ -b "$_p" ] && { echo "$_p"; return 0; }
      ;;
    *)
      find_part_dev "$_spec" && return 0
      ;;
  esac
  return 1
}

GBOS_ROOT=$(arg_val gbos.root || true)
GBOS_DIR=$(arg_val gbos.dir || true)
[ -n "$GBOS_DIR" ] || GBOS_DIR="/gbos"
GBOS_DIR="/${GBOS_DIR#/}"
GBOS_DIR="${GBOS_DIR%/}"
[ -n "$GBOS_DIR" ] || GBOS_DIR="/gbos"
LOOP_MODE=0
ESP_DEV=""

if [ -n "$GBOS_ROOT" ]; then
  LOOP_MODE=1
  log "single-partition loop mode: gbos.root=$GBOS_ROOT gbos.dir=$GBOS_DIR"
  i=0
  while [ $i -lt 40 ]; do
    mdev -s 2>/dev/null || true
    ESP_DEV=$(resolve_root_dev "$GBOS_ROOT" || true)
    [ -n "$ESP_DEV" ] && break
    sleep 0.5
    i=$((i + 1))
  done
  [ -n "$ESP_DEV" ] || fail "gbos.root ($GBOS_ROOT) not found after 20s"
  log "found gbos.root at $ESP_DEV"
  mount -t ext4 -o rw,noatime "$ESP_DEV" /gbos 2>/dev/null \
    || mount -o rw "$ESP_DEV" /gbos \
    || fail "failed to mount gbos.root ($ESP_DEV)"
  G="/gbos${GBOS_DIR}"
else
  # Wait up to 20s for GBOS_ESP (USB-C NVMe enclosures can take several seconds to enumerate)
  i=0
  while [ $i -lt 40 ]; do
    mdev -s 2>/dev/null || true
    ESP_DEV=$(find_part_dev GBOS_ESP || true)
    [ -n "$ESP_DEV" ] && break
    sleep 0.5
    i=$((i + 1))
  done
  [ -n "$ESP_DEV" ] || fail "GBOS_ESP partition not found after 20s"
  log "found GBOS_ESP at $ESP_DEV"

  mount -t vfat -o rw,utf8,umask=000 "$ESP_DEV" /gbos 2>/dev/null \
    || mount -t vfat -o rw "$ESP_DEV" /gbos \
    || fail "failed to mount GBOS_ESP ($ESP_DEV)"
  G=/gbos/gbos
fi

[ -d "$G" ] || mkdir -p "$G"
[ -f "$G/gbos.cfg" ] && . "$G/gbos.cfg"

# Kernel cmdline overrides (take precedence over gbos.cfg)
_v=$(arg_val gbos.gpu || true); [ -n "$_v" ] && GPU_MODE="$_v"
_v=$(arg_val gbos.shell || true); [ -n "$_v" ] && SHELL_AT="$_v"
_v=$(arg_val gbos.debug || true); [ -n "$_v" ] && DEBUG_LOGS="$_v"
_v=$(arg_val gbos.density || true); [ -n "$_v" ] && DENSITY="$_v"

# Allocate persistent boot log folder GBOS_ESP/gbos/logs/boot-N
mkdir -p "$G/logs"
N=1
while [ -d "$G/logs/boot-$N" ]; do N=$((N + 1)); done
L="$G/logs/boot-$N"
mkdir -p "$L"
cat "$LOG_FILE" > "$L/stage0.log" 2>/dev/null || true
LOG_FILE="$L/stage0.log"
log "boot log dir: $L"
log "config: GPU_MODE=$GPU_MODE VULKAN_DESKTOP=$VULKAN_DESKTOP SHELL_AT=$SHELL_AT DENSITY=$DENSITY HWDETECT=$HWDETECT"
sync

# Now that persistent logging on GBOS_ESP is active, load Glymur display/GPU clocks, OLED panel, and msm
if [ -d "/lib/modules/$KREL" ]; then
  for _m in dispcc_glymur gpucc_glymur leds_qcom_lpg phy_qcom_edp \
            panel_samsung_atna33xc20 panel_edp msm; do
    modprobe "$_m" 2>/dev/null && log "display modprobe $_m OK" || true
  done
  mdev -s 2>/dev/null || true
  sync
fi

# Archive pstore crash logs from previous boot
if [ -d /sys/fs/pstore ] && ls /sys/fs/pstore/* >/dev/null 2>&1; then
  mkdir -p "$L/pstore-prev"
  cp -a /sys/fs/pstore/* "$L/pstore-prev/" 2>/dev/null || true
  log "archived previous pstore crash records into $L/pstore-prev"
fi

[ "$SHELL_AT" = "stage0" ] && shell "SHELL_AT=stage0"

# Locate super image: in LOOP_MODE always use $G/super.img; otherwise prefer GBOS_SUPER partition
SUPER_SRC=""
if [ "$LOOP_MODE" = 1 ]; then
  if [ -f "$G/super.img" ]; then
    SUPER_SRC="$G/super.img"
    log "using loop super image: $SUPER_SRC"
  else
    fail "missing $G/super.img in single-partition loop mode"
  fi
else
  SUPER_DEV=$(find_part_dev GBOS_SUPER || true)
  if [ -n "$SUPER_DEV" ]; then
    SUPER_SRC="$SUPER_DEV"
    log "using super partition: $SUPER_DEV"
  elif [ -f "$G/super.img" ]; then
    SUPER_SRC="$G/super.img"
    log "using super image file: $SUPER_SRC"
  else
    fail "neither GBOS_SUPER partition nor $G/super.img found"
  fi
fi

LAYOUT="$G/super.layout"
[ -f "$LAYOUT" ] || fail "missing $LAYOUT"

# Ensure enough loop devices exist (apexd-bootstrap activates ~30+ APEXes)
i=0
while [ $i -lt 64 ]; do
  [ -b "/dev/loop$i" ] || mknod -m 660 "/dev/loop$i" b 7 "$i" 2>/dev/null || true
  [ -b "/dev/block/loop$i" ] || mknod -m 660 "/dev/block/loop$i" b 7 "$i" 2>/dev/null || true
  i=$((i + 1))
done

losetup -r /dev/loop7 "$SUPER_SRC" || fail "losetup super ($SUPER_SRC) failed"
ln -sf /dev/loop7 /dev/block/by-name/super
[ -b /dev/block/loop7 ] || mknod -m 600 /dev/block/loop7 b 7 7 2>/dev/null || true

target() { case "$1" in system_a) echo /new;; *) echo "/new/${1%_a}";; esac; }

i=0
while read -r n start len _rest; do
  [ -n "$n" ] || continue
  t=$(target "$n")
  mkdir -p "$t" 2>/dev/null || true
  off=$((start * 512))
  if losetup -r -o "$off" "/dev/loop$i" "$SUPER_SRC" && mount -t erofs -o ro "/dev/loop$i" "$t"; then
    log "mounted $n (sector $start, len $len) -> $t"
  else
    log "mount $n FAILED"
    [ "$n" = "system_a" ] && fail "system_a mount failed"
  fi
  i=$((i + 1))
done < "$LAYOUT"

# Create device-mapper linear nodes for Android dynamic partitions via dmctl
if [ -x /new/system/bin/dmctl ] && [ -x /new/system/bin/bootstrap/linker64 ]; then
  [ -c /dev/device-mapper ] || { [ -c /dev/mapper/control ] && ln -sf /dev/mapper/control /dev/device-mapper || mknod -m 600 /dev/device-mapper c 10 236 2>/dev/null || true; }
  [ -b /dev/block/loop7 ] || mknod -m 600 /dev/block/loop7 b 7 7 2>/dev/null || true
  mount --bind /dev /new/dev
  mount --bind /proc /new/proc
  mount --bind /sys /new/sys
  dmctl() { LD_LIBRARY_PATH=/system/lib64/bootstrap:/system/lib64 chroot /new /system/bin/bootstrap/linker64 /system/bin/dmctl "$@"; }
  while read -r n start len _rest; do
    [ -n "$n" ] || continue
    _dmout=$(dmctl create "$n" -ro linear 0 "$len" /dev/block/loop7 "$start" 2>&1); _dmrc=$?
    log "dmctl $n = super[$start +$len] rc=$_dmrc ${_dmout:+($_dmout)}"
  done < "$LAYOUT"
  umount /new/sys /new/proc /new/dev 2>/dev/null || true
else
  log "WARNING: dmctl not found in /new/system/bin; skipping dm-linear setup"
fi
mdev -s 2>/dev/null || true

# Run hardware/runtime hook.sh from ESP (editable without rebuilding initramfs)
if [ -f "$G/hook.sh" ]; then
  log "running $G/hook.sh"
  . "$G/hook.sh"
fi

# Mount persistent /metadata and /data ext4 partitions or loop images (fallback to tmpfs)
META_DEV=""
DATA_DEV=""
if [ "$LOOP_MODE" = 1 ]; then
  if [ -f "$G/metadata.img" ] && losetup /dev/loop8 "$G/metadata.img"; then
    META_DEV=/dev/loop8
    log "metadata: attached loop image $G/metadata.img -> $META_DEV"
  fi
  if [ -f "$G/userdata.img" ] && losetup /dev/loop9 "$G/userdata.img"; then
    DATA_DEV=/dev/loop9
    log "data: attached loop image $G/userdata.img -> $DATA_DEV"
  fi
else
  META_DEV=$(find_part_dev GBOS_META || true)
  DATA_DEV=$(find_part_dev GBOS_DATA || true)
fi

if [ -n "$META_DEV" ]; then
  mkdir -p /new/metadata
  if mount -t ext4 -o noatime,nosuid,nodev "$META_DEV" /new/metadata; then
    log "metadata: ext4 $META_DEV"
  else
    log "metadata: ext4 mount FAILED on $META_DEV, using tmpfs"
    mount -t tmpfs tmpfs /new/metadata
  fi
else
  mkdir -p /new/metadata
  mount -t tmpfs tmpfs /new/metadata
  log "metadata: tmpfs (no metadata source)"
fi

if [ -n "$DATA_DEV" ]; then
  # Auto-expand GBOS_DATA (p4) to fill unallocated space on the external boot SSD (never in LOOP_MODE)
  _esp_bn=${ESP_DEV##*/}
  _data_bn=${DATA_DEV##*/}
  _esp_disk=$(basename "$(readlink -f "/sys/class/block/$_esp_bn/.." 2>/dev/null)" 2>/dev/null || true)
  _data_disk=$(basename "$(readlink -f "/sys/class/block/$_data_bn/.." 2>/dev/null)" 2>/dev/null || true)
  _data_pno=$(cat "/sys/class/block/$_data_bn/partition" 2>/dev/null || true)
  if [ "$LOOP_MODE" != 1 ] && [ -n "$_esp_disk" ] && [ "$_esp_disk" = "$_data_disk" ] && [ "$_data_pno" = "4" ] \
     && grep -qx "PARTNAME=GBOS_DATA" "/sys/class/block/$_data_bn/uevent" 2>/dev/null \
     && [ -x /bin/partresize ] && [ -x /new/system/bin/sgdisk ] \
     && [ -x /new/system/bin/e2fsck ] && [ -x /new/system/bin/resize2fs ] \
     && [ -x /new/system/bin/bootstrap/linker64 ]; then
    _disk_sec=$(cat "/sys/class/block/$_data_disk/size" 2>/dev/null || echo 0)
    _p4_start=$(cat "/sys/class/block/$_data_bn/start" 2>/dev/null || echo 0)
    _p4_sec=$(cat "/sys/class/block/$_data_bn/size" 2>/dev/null || echo 0)
    _free_sec=$((_disk_sec - _p4_start - _p4_sec))
    if [ "$_free_sec" -gt 1048576 ]; then
      log "data: expanding GBOS_DATA ($DATA_DEV on /dev/$_data_disk) into $((_free_sec / 2048)) MiB unallocated space..."
      mount --bind /dev /new/dev
      mount --bind /proc /new/proc
      mount --bind /sys /new/sys
      _sysrun() {
        _bin="$1"; shift
        LD_LIBRARY_PATH=/system/lib64/bootstrap:/system/lib64 chroot /new /system/bin/bootstrap/linker64 "/system/bin/$_bin" "$@"
      }
      _pinfo=$(_sysrun sgdisk --info=4 "/dev/$_data_disk" 2>&1 || true)
      _type_guid=$(echo "$_pinfo" | awk '/Partition GUID code:/ {print $4}')
      _part_guid=$(echo "$_pinfo" | awk '/Partition unique GUID:/ {print $4}')
      if [ -n "$_type_guid" ] && [ -n "$_part_guid" ]; then
        _sysrun sgdisk --move-second-header "/dev/$_data_disk" >> "$LOG_FILE" 2>&1 || true
        if _sysrun sgdisk --delete=4 --new="4:${_p4_start}:0" --typecode="4:${_type_guid}" --partition-guid="4:${_part_guid}" --change-name="4:GBOS_DATA" "/dev/$_data_disk" >> "$LOG_FILE" 2>&1; then
          _new_end=$(_sysrun sgdisk --info=4 "/dev/$_data_disk" 2>/dev/null | awk '/Last sector:/ {print $3}')
          if [ -n "$_new_end" ] && [ "$_new_end" -gt "$_p4_start" ]; then
            _new_sec=$((_new_end - _p4_start + 1))
            if /bin/partresize "/dev/$_data_disk" 4 "$((_p4_start * 512))" "$((_new_sec * 512))" >> "$LOG_FILE" 2>&1; then
              log "data: kernel notified of resized $DATA_DEV (${_new_sec} sectors)"
              _sysrun e2fsck -p -f "$DATA_DEV" >> "$LOG_FILE" 2>&1; _frc=$?
              log "data: e2fsck rc=$_frc"
              if [ "$_frc" -le 1 ]; then
                if _sysrun resize2fs -f "$DATA_DEV" >> "$LOG_FILE" 2>&1; then
                  log "data: resize2fs OK"
                else
                  log "data: resize2fs FAILED (continuing with existing fs)"
                fi
              fi
            else
              log "data: partresize ioctl FAILED (will take effect on next reboot)"
            fi
          fi
        else
          log "data: sgdisk expand FAILED"
        fi
      else
        log "data: could not parse p4 GUIDs from sgdisk; output: $(echo "$_pinfo" | tr '\n' ' ')"
      fi
      umount /new/sys /new/proc /new/dev 2>/dev/null || true
      sync
    fi
  fi

  mkdir -p /new/data
  _data_opts="noatime,nosuid,nodev"
  [ "$LOOP_MODE" = 1 ] && _data_opts="noatime,nosuid,nodev,discard"
  if mount -t ext4 -o "$_data_opts" "$DATA_DEV" /new/data 2>/dev/null || mount -t ext4 -o noatime,nosuid,nodev "$DATA_DEV" /new/data; then
    log "data: ext4 $DATA_DEV ($(df -h /new/data 2>/dev/null | awk 'NR==2{print $4}') free)"
    if [ ! -e /new/data/.gbos_init ]; then
      chown 1000:1000 /new/data 2>/dev/null || true
      chmod 0771 /new/data 2>/dev/null || true
      : > /new/data/.gbos_init
    fi
  else
    log "data: ext4 mount FAILED on $DATA_DEV, using tmpfs"
    mount -t tmpfs -o mode=0771 tmpfs /new/data
  fi
else
  mkdir -p /new/data
  mount -t tmpfs -o mode=0771 tmpfs /new/data
  log "data: tmpfs (GBOS_DATA not found)"
fi

# Ensure DRM device nodes exist with 0666; prefer real GPU (msm/virtio) over simpledrm on card0
mkdir -p -m 0755 /dev/dri
for _c in /sys/class/drm/card[0-9]* /sys/class/drm/renderD[0-9]*; do
  [ -f "$_c/dev" ] || continue
  _name=${_c##*/}
  _dev=$(cat "$_c/dev")
  [ -c "/dev/dri/$_name" ] || mknod -m 0666 "/dev/dri/$_name" c "${_dev%:*}" "${_dev#*:}"
done
_prim=""
for _c in /sys/class/drm/card[0-9]*; do
  case "${_c##*/}" in card*-*) continue;; esac
  _drv=$(readlink "$_c/device/driver" 2>/dev/null || true); _drv=${_drv##*/}
  case "$_drv" in msm|virtio_gpu|virtio-pci) _prim=${_c##*/}; break;; esac
done
if [ -z "$_prim" ]; then
  for _s in /sys/class/drm/card*-*/status; do
    [ -f "$_s" ] || continue
    if grep -q '^connected' "$_s" 2>/dev/null; then
      _prim=${_s%/status}; _prim=${_prim##*/}; _prim=${_prim%%-*}; break
    fi
  done
fi
if [ -n "$_prim" ] && [ "$_prim" != "card0" ] && [ -f "/sys/class/drm/$_prim/dev" ]; then
  _pdev=$(cat "/sys/class/drm/$_prim/dev")
  rm -f /dev/dri/card0
  mknod -m 0666 /dev/dri/card0 c "${_pdev%:*}" "${_pdev#*:}"
  log "drm: promoted $_prim ($_pdev) to /dev/dri/card0"
fi
chmod 0666 /dev/dri/* 2>/dev/null || true

# Standard dirs and char devices Android second-stage init expects (when bypassing first-stage init)
mkdir -p -m 0755 /dev/socket /dev/block /dev/input /dev/snd /dev/bus/usb
mknod -m 666 /dev/ptmx c 5 2 2>/dev/null || true
mknod -m 666 /dev/zero c 1 5 2>/dev/null || true
mknod -m 666 /dev/random c 1 8 2>/dev/null || true
mknod -m 666 /dev/urandom c 1 9 2>/dev/null || true
mknod -m 666 /dev/null c 1 3 2>/dev/null || true

# Optional recovery shell right before switch_root
[ "$SHELL_AT" = "pre_android" ] && shell "SHELL_AT=pre_android (Android root at /new)"

# Save kernel log snapshot before moving /gbos into Android root
dmesg > "$L/stage0-dmesg.txt" 2>/dev/null || true
sync

# Keep GBOS dir mounted inside Android at /postinstall/gbos so late firmware and logs remain reachable.
# In LOOP_MODE, bind-mount ONLY $G (not the whole host root partition) onto a tiny tmpfs at /new/postinstall.
if [ -d /new/postinstall ]; then
  if [ "$LOOP_MODE" = 1 ]; then
    if mount -t tmpfs -o mode=0755,size=1M tmpfs /new/postinstall 2>/dev/null \
       && mkdir -p /new/postinstall/gbos \
       && mount --bind "$G" /new/postinstall/gbos 2>/dev/null; then
      [ -w "$FWP" ] && echo -n /postinstall/gbos/firmware > "$FWP"
      LOG_FILE="/new/postinstall/gbos/logs/boot-$N/stage0.log"
    fi
  else
    if mount --move /gbos /new/postinstall 2>/dev/null || mount --bind /gbos /new/postinstall 2>/dev/null; then
      [ -w "$FWP" ] && echo -n /postinstall/gbos/firmware > "$FWP"
      LOG_FILE="/new/postinstall/gbos/logs/boot-$N/stage0.log"
    fi
  fi
fi

[ "${EXTRA_SLEEP:-0}" -gt 0 ] 2>/dev/null && sleep "$EXTRA_SLEEP"

# Switch UTS osrelease from 7.3.10 to 6.18.10 for Android 17 (26Q2/SDK 3700) netbpfload compatibility
# (Android 17 netd@funcs.o gates 7.3.x BPF programs to Android 18 / SDK 3800 and caps 26Q2 at < 7.3.0).
if [ -w /proc/sys/kernel/osrelease ]; then
  echo "6.18.10-android17-a16gbos1+" > /proc/sys/kernel/osrelease 2>/dev/null \
    && log "uts: set Android compat osrelease=$(cat /proc/sys/kernel/osrelease)" || true
fi

rm -f /dev/binder /dev/hwbinder /dev/vndbinder
mount --move /dev /new/dev
mount --move /proc /new/proc
mount --move /sys /new/sys
mkdir -p /new/sys/fs/selinux
mount -t selinuxfs selinuxfs /new/sys/fs/selinux 2>/dev/null || true
for d in mnt debug_ramdisk second_stage_resources; do
  mkdir -p "/new/$d"
  mount -t tmpfs -o mode=0755 tmpfs "/new/$d" 2>/dev/null || true
done

log "switching root -> /system/bin/init selinux_setup"
exec switch_root /new /system/bin/init selinux_setup
