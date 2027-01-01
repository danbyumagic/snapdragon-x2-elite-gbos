# hook.sh — sourced by stage0_init.sh with Android partitions mounted at /new and ESP at /gbos
# Editable directly on the FAT32 GBOS_ESP partition without rebuilding the kernel or initramfs.

log "hook: starting Zenbook A16 hook.sh"

# Point firmware loader at the ESP firmware directory during coldplug
if [ -d "$G/firmware" ] && [ -w "$FWP" ]; then
  if [ -f "$G/firmware/updates/ath12k/QCC2072/hw1.0/board.bin" ] && [ ! -f "$G/firmware/ath12k/QCC2072/hw1.0/board.bin" ]; then
    mkdir -p "$G/firmware/ath12k/QCC2072/hw1.0"
    cp "$G/firmware/updates/ath12k/QCC2072/hw1.0/board.bin" "$G/firmware/ath12k/QCC2072/hw1.0/board.bin" 2>/dev/null || true
    log "hook: copied QCC2072 board.bin override into firmware search path"
  fi
  echo -n "$G/firmware" > "$FWP"
fi

# Allow 2-ch stereo playback on MultiMedia1 (hw:0,0) for Android's primary audio HAL
# (stock GLYMUR-ASUS-Zenbook-A16-UX3607OA-tplg.bin sets channels_min=4, channels_max=4 at 0x767c)
for _tplg in \
  "$G/firmware/qcom/glymur/GLYMUR-ASUS-Zenbook-A16-UX3607OA-tplg.bin" \
  "$G/firmware/updates/qcom/glymur/GLYMUR-ASUS-Zenbook-A16-UX3607OA-tplg.bin"; do
  [ -f "$_tplg" ] || continue
  _sz=$(stat -c %s "$_tplg" 2>/dev/null || echo 0)
  if [ "$_sz" = 46324 ]; then
    _tag=$(dd if="$_tplg" bs=1 skip=30268 count=20 2>/dev/null || true)
    _ch=$(dd if="$_tplg" bs=1 skip=30332 count=8 2>/dev/null | od -An -tx1 | tr -d ' \n')
    if [ "$_tag" = "MultiMedia1 Playback" ] && [ "$_ch" = "0400000004000000" ]; then
      [ -f "${_tplg}.orig" ] || cp "$_tplg" "${_tplg}.orig" 2>/dev/null || true
      if printf '\002' | dd of="$_tplg" bs=1 seek=30332 count=1 conv=notrunc 2>/dev/null; then
        log "hook: patched MultiMedia1 channels_min 4->2 in $_tplg"
      else
        log "hook: failed to patch $_tplg"
      fi
    elif [ "$_tag" = "MultiMedia1 Playback" ] && [ "$_ch" = "0200000004000000" ]; then
      log "hook: $_tplg already has MultiMedia1 channels_min=2"
    fi
  fi
done

# Coldplug kernel modules from GBOS_ESP/gbos/modules.erofs (preferred; avoids FAT32 case collisions)
# or unpacked GBOS_ESP/gbos/modules/lib/modules/<krel>.
KREL=$(uname -r)
_have_mods=0
if [ "${HWDETECT:-1}" != 0 ] && [ -f "$G/modules.erofs" ]; then
  log "hook: mounting module archive $G/modules.erofs -> /lib/modules"
  [ -b /dev/loop13 ] || mknod -m 600 /dev/loop13 b 7 13 2>/dev/null || true
  mkdir -p /lib/modules
  if losetup -r /dev/loop13 "$G/modules.erofs" && mount -t erofs -o ro /dev/loop13 /lib/modules; then
    _have_mods=1
  else
    log "hook: modules.erofs mount FAILED"
  fi
elif [ "${HWDETECT:-1}" != 0 ] && [ -d "$G/modules/lib/modules/$KREL" ]; then
  log "hook: binding module tree from $G/modules/lib/modules/$KREL"
  mkdir -p "/lib/modules/$KREL"
  mount --bind "$G/modules/lib/modules/$KREL" "/lib/modules/$KREL" 2>/dev/null && _have_mods=1 || true
fi

if [ "$_have_mods" = 1 ]; then
  # Preload cfg80211 with static regdomain, gpio_shared_proxy, and reset_gpio BEFORE modalias coldplug loads ath12k_wifi7 / wsa884x
  modprobe -q cfg80211 ieee80211_regdom=US 2>/dev/null || true
  modprobe -q gpio_shared_proxy 2>/dev/null || true
  modprobe -q reset_gpio 2>/dev/null || true
  modprobe -q reset_qcom_pdc 2>/dev/null || true
  # Trigger modalias loading for all discovered devices (PCI, USB, platform, sound, I2C, HID)
  # Hold back WCD9378 (sdw:m0217p0110) until 7630000.soundwire finishes qcom_swrm_init() below.
  for _ma in $(find /sys/devices -name modalias -exec cat {} + 2>/dev/null | sort -u); do
    case "$_ma" in *sdw:*0217*0110*) continue ;; esac
    modprobe -q "$_ma" 2>/dev/null || true
  done
  # Explicitly probe key A16 drivers: QRTR/PDR (audio+battery), Wi-Fi, battery/USB-PD, HID/EC, AVF net,
  # plus child MFD/I2C/GLINK sync_state consumers (qcom_pm8008_regulator, camera sensors, SOCCP RTC, SPMI ADC)
  for _m in msm qrtr qrtr_mhi qrtr_smd apr qcom_pd_mapper qcom_battmgr ps883x snd_ctl_led \
            gpio_shared_proxy reset_gpio reset_qcom_pdc ath12k_wifi7 ath12k btqca hci_uart hid_asus i2c_hid_of \
            asus_glymur_ec qcom_q6v5_pas qcom_pm8008_regulator ov02c10 hm1092 rtc_qcom_glink \
            qcom_spmi_adc5 qcom_spmi_adc_tm5 zram tap vhost_net; do
    modprobe -q "$_m" 2>/dev/null || true
  done
  # 2nd modalias coldplug pass for child devices created by Pass 1 (MFD regulators, I2C sensors, GLINK/RPMSG)
  for _ma in $(find /sys/devices -name modalias -exec cat {} + 2>/dev/null | sort -u); do
    case "$_ma" in *sdw:*0217*0110*) continue ;; esac
    modprobe -q "$_ma" 2>/dev/null || true
  done
  # Preload Wi-Fi WPA2/WPA3/PMF/GCMP crypto, AF_ALG, Bluetooth profile, external FS, and netd netfilter modules
  # (FixItFoundry config builds ccm/cmac/aes-ce-ccm/ghash-ce/ip6table_nat as =m; Android cannot autoload kmods after switch_root)
  for _m in gf128mul aes_ce_blk aes_ce_ccm aes_neon_blk aes_neon_bs ghash_ce ccm cmac libarc4 \
            crc32_cryptoapi essiv af_alg algif_hash algif_skcipher algif_aead algif_rng \
            rfcomm bnep hidp exfat ntfs3 nls_utf8 nls_ascii \
            ip6table_nat ip6table_security ipt_ECN xt_CONNSECMARK \
            nfnetlink_log nfnetlink_queue nf_conntrack_ftp nf_conntrack_pptp \
            nf_nat_ftp nf_nat_pptp nf_conntrack_tftp nf_conntrack_sip \
            nf_conntrack_h323 nf_conntrack_irc nf_conntrack_netbios_ns nf_conntrack_amanda \
            xt_TCPMSS xt_NFLOG xt_NFQUEUE xt_u32 \
            xt_state xt_conntrack xt_comment xt_length xt_limit xt_mac xt_pkttype \
            xt_policy xt_statistic xt_string xt_time xt_CLASSIFY xt_LOG xt_cgroup \
            xt_multiport xt_addrtype xt_esp xt_iprange xt_dscp xt_DSCP xt_hl xt_HL \
            xt_recent xt_tcpmss xt_helper xt_hashlimit xt_connbytes xt_connlimit \
            xt_ecn xt_CHECKSUM; do
    modprobe -q "$_m" 2>/dev/null || true
  done
  log "hook: preloaded Wi-Fi WPA2/WPA3 crypto (ccm/cmac/aes_ce_ccm/ghash_ce) + netd netfilter modules"
  if [ "${AUDIO_ENABLE:-1}" = 1 ]; then
    # Load shared-GPIO proxy, LPASS pinctrl/clocks, SoundWire, macros, WSA amps, SDCA function, and QDSP6 first.
    # Deliberately hold back snd_soc_wcd9378 until 7630000.soundwire finishes qcom_swrm_init() to avoid a 5s probe deadlock.
    for _m in gpio_shared_proxy reset_gpio pinctrl_sm8650_lpass_lpi lpasscc_glymur \
              snd_soc_wsa884x snd_soc_sdca_class_function \
              snd_soc_lpass_wsa_macro snd_soc_lpass_rx_macro \
              snd_soc_lpass_tx_macro snd_soc_lpass_va_macro soundwire_qcom \
              q6core q6prm q6prm_clocks snd_q6apm q6apm_dai q6apm_lpass_dais \
              snd_soc_hdmi_codec snd_soc_x1e80100; do
      modprobe -q "$_m" 2>/dev/null || true
    done
    if [ -d /sys/bus/platform/devices/7630000.soundwire ]; then
      _i=0
      _rs=""
      while [ $_i -lt 50 ]; do
        _rs=$(cat /sys/bus/platform/devices/7630000.soundwire/power/runtime_status 2>/dev/null || true)
        case "$_rs" in active|suspended|suspending|resuming) break ;; esac
        sleep 0.1
        _i=$((_i + 1))
      done
      log "hook: 7630000.soundwire runtime_status=${_rs:-unknown} after ${_i}00ms; loading snd_soc_wcd9378"
    fi
    modprobe -q snd_soc_wcd9378 2>/dev/null || true
  fi
  mdev -s 2>/dev/null || true
fi

# Provide /dev/wlan (null-backed) so Qualcomm libwifi-hal.so wifi_load_driver / wifi_wait_for_driver_ready
# succeed immediately against mainline ath12k_wifi7's wlan0 interface
[ -e /dev/wlan ] || mknod -m 0666 /dev/wlan c 1 3 2>/dev/null || true
chmod 0666 /dev/wlan 2>/dev/null || true

# Ensure AVF virtualization devices are accessible to crosvm / virtualizationservice
for _vd in /dev/kvm /dev/vhost-vsock; do
  [ -e "$_vd" ] && chmod 0666 "$_vd" 2>/dev/null || true
done

# Allow Android system_server (KeyboardBacklightController) to write asus::kbd_backlight
if [ -e /sys/class/leds/asus::kbd_backlight/brightness ]; then
  chmod 0666 /sys/class/leds/asus::kbd_backlight/brightness 2>/dev/null || true
  log "hook: enabled write permissions on asus::kbd_backlight/brightness"
fi

# Wait briefly for Wi-Fi / GPU firmware if msm or ath12k is loaded
if grep -q '^ath12k' /proc/modules 2>/dev/null; then
  i=0
  while [ $i -lt 10 ] && ! ls /sys/class/net/wl* >/dev/null 2>&1; do
    sleep 0.5; i=$((i + 1))
  done
  log "hook: network interfaces: $(ls /sys/class/net 2>/dev/null | tr '\n' ' ')"
  # Now that PCIe 0004:01:00.0 (QCC2072) is up, ensure hci_uart binds the pwrseq_pcie_m2 serdev node on ttyHS1
  modprobe -q hci_uart 2>/dev/null || true
fi

# Configure zram swap (safe, RAM-only, no disk writeback)
if [ -n "${ZRAM:-}" ] && [ "$ZRAM" != 0 ] && [ "$ZRAM" != off ]; then
  if [ ! -e /sys/block/zram0/disksize ]; then
    modprobe zram 2>/dev/null || true
  fi
  if [ -e /sys/block/zram0/disksize ]; then
    _mem_kb=$(sed -n 's/^MemTotal: *\([0-9]*\) kB/\1/p' /proc/meminfo)
    _bytes=""
    case "$ZRAM" in
      1|on|yes) _bytes=$((_mem_kb * 1024 / 2));;
      *%) _p=${ZRAM%\%}; _bytes=$((_mem_kb * 1024 * _p / 100));;
      *[Gg]) _p=${ZRAM%?}; _bytes=$((_p * 1073741824));;
      *[Mm]) _p=${ZRAM%?}; _bytes=$((_p * 1048576));;
    esac
    if [ -n "$_bytes" ] && [ "$_bytes" -gt 0 ]; then
      echo "${ZRAM_ALGO:-lz4}" > /sys/block/zram0/comp_algorithm 2>/dev/null || true
      echo "$_bytes" > /sys/block/zram0/disksize 2>/dev/null && \
        mkswap /dev/zram0 >/dev/null 2>&1 && swapon /dev/zram0 2>/dev/null && \
        log "hook: zram swap enabled ($_bytes bytes, ${ZRAM_ALGO:-lz4})" || \
        log "hook: zram setup skipped/failed"
    fi
  fi
fi

# Optional software-rendering override (safe mode) or Vulkan desktop override via tmpfs overlay on build.prop
if [ "$GPU_MODE" = "softpipe" ] || [ "${VULKAN_DESKTOP:-0}" = "1" ] || [ -n "${DENSITY:-}" ]; then
  cp /new/vendor/build.prop /tmp/vendor_build.prop
  if [ "$GPU_MODE" = "softpipe" ]; then
    log "hook: GPU_MODE=softpipe -> forcing software rendering (LIBGL_ALWAYS_SOFTWARE=1)"
    {
      echo ""
      echo "# Overridden by gbos.cfg GPU_MODE=softpipe"
      echo "ro.hardware.vulkan=none"
      echo "ro.hwui.use_vulkan=false"
      echo "debug.renderengine.backend=skiaglthreaded"
      echo "debug.renderengine.vulkan=false"
      echo "debug.hwui.renderer=skiagl"
    } >> /tmp/vendor_build.prop
    # Export LIBGL_ALWAYS_SOFTWARE=1 to init/zygote/surfaceflinger via an init override rc
    cat > /tmp/gbos_swrender.rc <<'EOF'
on early-init
    export LIBGL_ALWAYS_SOFTWARE 1
    export GALLIUM_DRIVER softpipe
EOF
    if [ -f /new/vendor/etc/init/a16-gpu-override.rc ]; then
      mount --bind /tmp/gbos_swrender.rc /new/vendor/etc/init/a16-gpu-override.rc 2>/dev/null || true
    fi
  fi
  if [ "${VULKAN_DESKTOP:-0}" = "1" ] && [ "$GPU_MODE" != "softpipe" ]; then
    log "hook: VULKAN_DESKTOP=1 -> enabling Turnip Vulkan desktop (experimental)"
    sed -i 's/^ro\.hwui\.use_vulkan=.*/ro.hwui.use_vulkan=true/' /tmp/vendor_build.prop
    sed -i 's/^debug\.renderengine\.backend=.*/debug.renderengine.backend=skiavkthreaded/' /tmp/vendor_build.prop
    sed -i 's/^debug\.renderengine\.vulkan=.*/debug.renderengine.vulkan=true/' /tmp/vendor_build.prop
    sed -i 's/^debug\.hwui\.renderer=.*/debug.hwui.renderer=skiavk/' /tmp/vendor_build.prop
  fi
  if [ -n "${DENSITY:-}" ]; then
    log "hook: overriding ro.sf.lcd_density=$DENSITY"
    sed -i '/^ro\.sf\.lcd_density=/d' /tmp/vendor_build.prop
    echo "ro.sf.lcd_density=$DENSITY" >> /tmp/vendor_build.prop
  fi
  chmod 0600 /tmp/vendor_build.prop
  mount --bind /tmp/vendor_build.prop /new/vendor/build.prop 2>/dev/null || log "hook: build.prop bind failed"
fi

# Neutralize missing/noisy system/system_ext/vendor init scripts if present
: > /tmp/empty.rc
for _rc in \
  /new/system/etc/init/check_tpm_clear.rc \
  /new/system/etc/init/gscutil.rc \
  /new/system/etc/init/perfetto.rc \
  /new/system/etc/init/timberslide.rc \
  /new/system/etc/init/udsattestation.rc \
  /new/system/etc/init/pinweaver_storaged.rc \
  /new/system_ext/etc/init/apgetty.rc \
  /new/vendor/etc/init/a16-diag.rc \
  /new/vendor/etc/init/android.hardware.sensors-service-multihal.rc \
  /new/vendor/etc/init/hw/init.qti.ufs.rc \
  /new/vendor/etc/init/hal_desktop_charge_control_default.rc \
  /new/vendor/etc/init/suspend_notification_service.rc \
  /new/vendor/etc/init/touchpad-inhibitor-service.rc \
  /new/vendor/etc/init/vendor.qti.adsprpc-guestos-service.rc \
  /new/vendor/etc/init/vendor.qti.audio-adsprpc-service.rc \
  /new/vendor/etc/init/vendor.qti.cdsprpc-service.rc \
  /new/vendor/etc/init/vendor.sensors.sscrpcd.rc; do
  [ -f "$_rc" ] && mount --bind /tmp/empty.rc "$_rc" 2>/dev/null && log "hook: masked $_rc" || true
done
# Mask absent Sensors multihal VINTF fragment so SensorService does not stall system_server for 25s waiting for ISensors/default
if [ -f /new/vendor/etc/vintf/manifest/android.hardware.sensors-multihal.xml ]; then
  printf '<manifest version="9.0" type="device">\n</manifest>\n' > /tmp/empty_vintf.xml
  chmod 0644 /tmp/empty_vintf.xml
  mount --bind /tmp/empty_vintf.xml /new/vendor/etc/vintf/manifest/android.hardware.sensors-multihal.xml 2>/dev/null && \
    log "hook: masked /new/vendor/etc/vintf/manifest/android.hardware.sensors-multihal.xml" || true
fi
log "hook: s2idle power rules active (v2)"

# Optional runtime Mesa EGL / Turnip Vulkan library overrides (multi-plane YUV mapper5 fix without rebuilding super.img)
if [ -f "$G/libEGL_mesa.so" ] && [ -f /new/vendor/lib64/egl/libEGL_mesa.so ]; then
  cp -f "$G/libEGL_mesa.so" /tmp/libEGL_mesa.so && chmod 0644 /tmp/libEGL_mesa.so && \
    mount --bind /tmp/libEGL_mesa.so /new/vendor/lib64/egl/libEGL_mesa.so 2>/dev/null && \
    log "hook: overlaid /vendor/lib64/egl/libEGL_mesa.so (multi-plane YUV mapper5)" || true
fi
if [ -f "$G/vulkan.freedreno.so" ] && [ -f /new/vendor/lib64/hw/vulkan.freedreno.so ]; then
  cp -f "$G/vulkan.freedreno.so" /tmp/vulkan.freedreno.so && chmod 0644 /tmp/vulkan.freedreno.so && \
    mount --bind /tmp/vulkan.freedreno.so /new/vendor/lib64/hw/vulkan.freedreno.so 2>/dev/null && \
    log "hook: overlaid /vendor/lib64/hw/vulkan.freedreno.so (multi-plane YUV mapper5)" || true
fi

# Provide a persistent 1 MiB /dev/block/by-name/misc block device for android.hardware.boot-service (IBootControl)
_misc_img="$G/misc.img"
if [ ! -f "$_misc_img" ]; then
  dd if=/dev/zero of="$_misc_img" bs=1048576 count=1 2>/dev/null || true
  sync
fi
if [ -f "$_misc_img" ]; then
  _misc_loop=$(losetup -f 2>/dev/null || true)
  if [ -n "$_misc_loop" ] && losetup "$_misc_loop" "$_misc_img" 2>/dev/null; then
    _mlname=${_misc_loop##*/}
    mkdir -p /dev/block/by-name
    [ -b "/dev/block/$_mlname" ] || ln -sf "$_misc_loop" "/dev/block/$_mlname"
    ln -sf "/dev/block/$_mlname" /dev/block/by-name/misc
    chmod 0666 "$_misc_loop" "/dev/block/$_mlname" 2>/dev/null || true
    log "hook: attached $_misc_img -> $_misc_loop (/dev/block/by-name/misc)"
  else
    log "hook: FAILED to attach $_misc_img to loop device"
  fi
fi

# Lightweight Android-side logging + hardware post-init (reuses the masked suspend_diagnostics.rc slot)
_logrc_slot=/new/vendor/etc/init/suspend_diagnostics.rc
if [ -n "${N:-}" ] && [ -f "$_logrc_slot" ]; then
  _AL="/postinstall/gbos/logs/boot-$N"
  cat > /dev/.gbos_hw_init.sh <<'HWEOF'
#!/system/bin/sh
AL="$1"
# Relax ext4 journal commit interval on USB SSD to avoid UI fsync stalls
mount -o remount,commit=30,noatime /data 2>/dev/null || true

# Ensure /dev/wlan, AVF virtualization nodes, and keyboard backlight LED stay writable after ueventd runs
[ -e /dev/wlan ] || /system/bin/mknod -m 0666 /dev/wlan c 1 3 2>/dev/null || true
chmod 0666 /dev/wlan 2>/dev/null || true
chmod 0666 /dev/kvm /dev/vhost-vsock /dev/vhost-net /dev/tun 2>/dev/null || true
for _led in /sys/class/leds/*kbd_backlight*/brightness; do
  [ -e "$_led" ] || continue
  chown system:system "$_led" 2>/dev/null || true
  chmod 0666 "$_led" 2>/dev/null || true
done

# Battery & s2idle optimizations (ported from FixItFoundry/zenbook-a16-linux 90-asus-zenbook-a16-power.rules)
echo s2idle > /sys/power/mem_sleep 2>/dev/null || true
[ -f /postinstall/gbos/gbos.cfg ] && . /postinstall/gbos/gbos.cfg 2>/dev/null || true
if [ "${ALLOW_S2IDLE:-1}" = 0 ] && [ -w /sys/power/wake_lock ]; then
  echo gbos_no_s2idle > /sys/power/wake_lock 2>/dev/null || true
fi
if [ -n "${PM_TEST:-}" ] && [ -w /sys/power/pm_test ]; then
  echo "$PM_TEST" > /sys/power/pm_test 2>/dev/null || true
fi
for _gov in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
  [ -w "$_gov" ] && echo schedutil > "$_gov" 2>/dev/null || true
done
# Apply SCMI CPU cluster frequency caps from FixItFoundry's measured Energy Model
# (CPU_PROFILE=balanced|powersave|performance in /gbos/gbos.cfg; default: balanced)
_cpu_prof="${CPU_PROFILE:-balanced}"
_set_cpu_boost() {
  _want="$1"
  [ -w /sys/devices/system/cpu/cpufreq/boost ] && echo "$_want" > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
  for _pol in policy0 policy6 policy12; do
    _bp="/sys/devices/system/cpu/cpufreq/$_pol/boost"
    [ -w "$_bp" ] || continue
    if [ "$_want" = "1" ] && [ -r "/sys/devices/system/cpu/cpufreq/$_pol/scaling_boost_frequencies" ]; then
      [ -n "$(tr -d '[:space:]' < "/sys/devices/system/cpu/cpufreq/$_pol/scaling_boost_frequencies" 2>/dev/null)" ] || continue
    fi
    echo "$_want" > "$_bp" 2>/dev/null || true
  done
}
_set_cpu_max() {
  _p="/sys/devices/system/cpu/cpufreq/$1"
  [ -w "$_p/scaling_max_freq" ] && [ -r "$_p/cpuinfo_max_freq" ] || return 0
  _ceil=$(cat "$_p/cpuinfo_max_freq" 2>/dev/null || echo 0)
  _want="$2"
  [ "$_ceil" -gt 0 ] 2>/dev/null && [ "$_want" -gt "$_ceil" ] 2>/dev/null && _want="$_ceil"
  echo "$_want" > "$_p/scaling_max_freq" 2>/dev/null || true
}
case "$_cpu_prof" in
  performance)
    _set_cpu_boost 1
    _set_cpu_max policy0 3609600; _set_cpu_max policy6 4723200; _set_cpu_max policy12 4723200
    ;;
  powersave)
    _set_cpu_boost 0
    _set_cpu_max policy0 2073600; _set_cpu_max policy6 2400000; _set_cpu_max policy12 2400000
    ;;
  balanced|*)
    _set_cpu_boost 0
    _set_cpu_max policy0 2918400; _set_cpu_max policy6 3628800; _set_cpu_max policy12 3628800
    ;;
esac
# Stop the 500 Hz x 3 SCMI mailbox polling storm on CPUCP DDR/LLCC devfreq devices
# (matches FixItFoundry 90-asus-zenbook-a16-power.rules; hardware DVFS runs autonomously on CPUCP).
for _df in /sys/class/devfreq/ddr /sys/class/devfreq/ddr-qos /sys/class/devfreq/llcc; do
  [ -w "$_df/polling_interval" ] && echo 0 > "$_df/polling_interval" 2>/dev/null || true
done
# Disable wakeup on PCIe4 Wi-Fi root port (0004:00:00.0) and QCC2072 endpoint (0004:01:00.0)
# (matches FixItFoundry 90-asus-zenbook-a16-power.rules so dw_pcie_suspend_noirq power-cycles WL_EN).
for _wp in /sys/bus/pci/devices/0004:00:00.0 /sys/bus/pci/devices/0004:01:00.0; do
  [ -w "$_wp/power/wakeup" ] && echo disabled > "$_wp/power/wakeup" 2>/dev/null || true
done
# Enable runtime PM auto on PCIe root ports (matches Ubuntu's ctrl=auto while keeping endpoints on)
for _rp in /sys/bus/pci/devices/0004:00:00.0 /sys/bus/pci/devices/0005:00:00.0; do
  [ -w "$_rp/power/control" ] && echo auto > "$_rp/power/control" 2>/dev/null || true
done
# Runtime PM auto on Qualcomm USB controllers / USB-A PHYs (matches FixItFoundry 90-asus-zenbook-a16-power.rules;
# do NOT force wakeup=disabled at boot so dwc3_suspend_common() does not call dwc3_core_exit() while awake)
for _ud in /sys/bus/platform/devices/a400000.usb /sys/bus/platform/devices/a600000.usb /sys/bus/platform/devices/a800000.usb; do
  [ -w "$_ud/power/control" ] && echo auto > "$_ud/power/control" 2>/dev/null || true
  [ -w "$_ud/power/autosuspend_delay_ms" ] && echo 200 > "$_ud/power/autosuspend_delay_ms" 2>/dev/null || true
done
for _drv in xhci-hcd qcom-qmp-usb-phy; do
  for _d in /sys/bus/platform/drivers/"$_drv"/*; do
    [ -w "$_d/power/control" ] && echo auto > "$_d/power/control" 2>/dev/null || true
  done
done
# Autosuspend internal Realtek USB3 SD card reader (0bda:0329) + its SCSI child & slow empty-slot polling to 15s
for _u in /sys/bus/usb/devices/*; do
  [ -f "$_u/idVendor" ] && [ -f "$_u/idProduct" ] || continue
  if [ "$(cat "$_u/idVendor" 2>/dev/null)" = "0bda" ] && [ "$(cat "$_u/idProduct" 2>/dev/null)" = "0329" ]; then
    [ -w "$_u/power/control" ] && echo auto > "$_u/power/control" 2>/dev/null || true
    [ -w "$_u/power/autosuspend_delay_ms" ] && echo 200 > "$_u/power/autosuspend_delay_ms" 2>/dev/null || true
    for _sd in $(find "$_u" -path '*/target*/*/power/control' 2>/dev/null); do
      _sdir=${_sd%/power/control}
      [ -w "$_sdir/power/control" ] && echo auto > "$_sdir/power/control" 2>/dev/null || true
      [ -w "$_sdir/power/autosuspend_delay_ms" ] && echo 200 > "$_sdir/power/autosuspend_delay_ms" 2>/dev/null || true
    done
    for _ep in $(find "$_u" -path '*/block/*/events_poll_msecs' 2>/dev/null); do
      [ -w "$_ep" ] && echo 15000 > "$_ep" 2>/dev/null || true
    done
  fi
done

# Wait up to 30s for GLYMUR ALSA sound card (ADSP + qcom_pd_mapper + reset_gpio + SoundWire)
C=""
i=0
while [ $i -lt 30 ]; do
  if [ -f /proc/asound/cards ]; then
    C=$(sed -n 's/^ *\([0-9][0-9]*\) \[GLYMUR.*/\1/p' /proc/asound/cards | head -n 1)
    [ -z "$C" ] && C=$(sed -n 's/^ *\([0-9][0-9]*\) \[.*/\1/p' /proc/asound/cards | head -n 1)
    [ -n "$C" ] && break
  fi
  sleep 1
  i=$((i + 1))
done

# Apply Zenbook A16 AudioReach MultiMedia1 -> WSA/WSA2 + 4x WSA8845 speakers + VA DMIC route
if [ -n "$C" ] && [ -x /system/bin/tinymix ]; then
  chmod 0666 /dev/snd/* 2>/dev/null || true
  # AudioReach exposes capture on MultiMedia2 (pcmC0D1c) while Android Cuttlefish primary audio HAL
  # opens card 0 device 0 (/dev/snd/pcmC0D0c) for Built-In Mic capture. Mirror D1c onto D0c.
  if [ ! -e "/dev/snd/pcmC${C}D0c" ] && [ -r "/sys/class/sound/pcmC${C}D1c/dev" ]; then
    _cdev=$(cat "/sys/class/sound/pcmC${C}D1c/dev" 2>/dev/null || true)
    if [ -n "$_cdev" ]; then
      mknod -m 0666 "/dev/snd/pcmC${C}D0c" c "${_cdev%:*}" "${_cdev#*:}" 2>/dev/null \
        || ln -sf "pcmC${C}D1c" "/dev/snd/pcmC${C}D0c" 2>/dev/null || true
      chown system:audio "/dev/snd/pcmC${C}D0c" 2>/dev/null || true
      chmod 0666 "/dev/snd/pcmC${C}D0c" 2>/dev/null || true
    fi
  fi
  tm() { /system/bin/tinymix -D "$C" "$1" "$2" >/dev/null 2>&1 || true; }
  tm 'WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia1' 1
  tm 'MultiMedia2 Mixer VA_CODEC_DMA_TX_0' 1
  for M in WSA WSA2; do
    tm "$M WSA RX0 MUX" AIF1_PB
    tm "$M WSA RX1 MUX" ZERO
    tm "$M WSA_RX0 INP0" RX0
    tm "$M WSA_RX1 INP0" RX0
    tm "$M WSA_COMP1 Switch" 1
    tm "$M WSA_COMP2 Switch" 1
    tm "$M WSA_RX0 Digital Volume" 81
    tm "$M WSA_RX1 Digital Volume" 77
  done
  for S in WooferLeft TweeterLeft WooferRight TweeterRight; do
    tm "$S COMP Switch" 1
    tm "$S BOOST Switch" 1
    tm "$S DAC Switch" 1
    tm "$S PBR Switch" 1
    tm "$S VISENSE Switch" 0
    tm "$S WSA MODE" 0
    tm "$S PA Volume" 6
  done
  tm 'VA Capture Switch' 1
  tm 'VA DEC0 MUX' VA_DMIC
  tm 'VA DMIC MUX0' DMIC0
  tm 'VA_AIF1_CAP Mixer DEC0' 1
  tm 'VA_DEC0 Volume' 100
  tm 'VA DEC1 MUX' VA_DMIC
  tm 'VA DMIC MUX1' DMIC1
  tm 'VA_AIF1_CAP Mixer DEC1' 1
  tm 'VA_DEC1 Volume' 100
fi

# Save one-shot post-boot hardware + dmesg snapshot ONLY when LOGCAT_ENABLE=1 (avoids SSD writes during normal use)
if [ "${LOGCAT_ENABLE:-0}" = "1" ] && [ -n "$AL" ] && [ -d "$AL" ]; then
  {
    echo "=== DF /data ==="; df -h /data 2>&1
    echo "=== SOUND CARDS ==="; cat /proc/asound/cards 2>&1; cat /proc/asound/pcm 2>&1; ls -la /dev/snd/ 2>&1
    echo "=== SOUNDWIRE SLAVES ==="
    for _sd in /sys/bus/soundwire/devices/*; do
      [ -f "$_sd/status" ] && echo "  $(basename "$_sd"): $(cat "$_sd/status" 2>/dev/null)"
    done
    [ -n "$C" ] && [ -x /system/bin/tinymix ] && { echo "=== TINYMIX (Speaker/WSA) ==="; /system/bin/tinymix -D "$C" 2>&1 | grep -iE 'WSA|Woofer|Tweeter|MultiMedia1' | head -n 45; }
    echo "=== POWER SUPPLY ==="
    for _ps in /sys/class/power_supply/*; do
      [ -d "$_ps" ] || continue
      echo "  $_ps: type=$(cat "$_ps/type" 2>/dev/null) status=$(cat "$_ps/status" 2>/dev/null) cap=$(cat "$_ps/capacity" 2>/dev/null) online=$(cat "$_ps/online" 2>/dev/null)"
    done
    echo "=== KBD BACKLIGHT ==="; ls -la /sys/class/leds/*kbd_backlight*/brightness 2>&1
    echo "=== WLAN / BT ==="; ls -la /dev/wlan 2>&1; ip link show wlan0 2>&1
    ls -la /sys/class/bluetooth/ /sys/bus/serial/devices/ 2>&1
    echo "=== DEFERRED PROBES ==="
    cat /sys/kernel/debug/devices_deferred 2>&1 || true
    echo "=== KVM / VSOCK / POWER ==="
    ls -la /dev/kvm /dev/vhost-vsock /dev/tun 2>&1
    echo "mem_sleep: $(cat /sys/power/mem_sleep 2>&1)"
    echo "pm_test: $(cat /sys/power/pm_test 2>&1)"
    echo "wake_lock: $(cat /sys/power/wake_lock 2>&1)"
    echo "wakeup_count: $(cat /sys/power/wakeup_count 2>&1)"
    echo "=== REMOTEPROCS ==="
    for _r in /sys/class/remoteproc/remoteproc*; do
      [ -r "$_r/name" ] && echo "  $(basename "$_r"): $(cat "$_r/name" 2>/dev/null)=$(cat "$_r/state" 2>/dev/null)"
    done
    echo "=== UNSYNCED STATE_SYNCED ==="
    for _ss in $(find /sys/devices -name state_synced 2>/dev/null); do
      [ "$(cat "$_ss" 2>/dev/null)" = "0" ] && echo "  UNSYNCED: ${_ss%/state_synced}"
    done
    for _p in /sys/bus/pci/devices/0004:00:00.0 /sys/bus/pci/devices/0004:01:00.0 \
              /sys/bus/pci/devices/0005:00:00.0 /sys/bus/pci/devices/0005:01:00.0 \
              /sys/bus/platform/devices/a400000.usb /sys/bus/platform/devices/a600000.usb /sys/bus/platform/devices/a800000.usb \
              /sys/bus/platform/devices/6c80000.soundwire /sys/bus/platform/devices/6ca0000.soundwire /sys/bus/platform/devices/7630000.soundwire; do
      [ -d "$_p" ] || continue
      echo "  $(basename "$_p"): ctrl=$(cat "$_p/power/control" 2>/dev/null) status=$(cat "$_p/power/runtime_status" 2>/dev/null) wakeup=$(cat "$_p/power/wakeup" 2>/dev/null)"
    done
    for _df in /sys/class/devfreq/ddr /sys/class/devfreq/ddr-qos /sys/class/devfreq/llcc; do
      [ -r "$_df/polling_interval" ] && echo "  devfreq $(basename "$_df"): polling_interval=$(cat "$_df/polling_interval" 2>/dev/null)"
    done
    echo "policy0 avail: $(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors 2>&1)"
    echo "policy0 governor: $(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_governor 2>&1)"
    echo "=== USB SPEEDS ==="
    for _u in /sys/bus/usb/devices/*/speed; do
      [ -f "$_u" ] || continue
      _d=${_u%/speed}
      echo "  $(basename "$_d"): speed=$(cat "$_u" 2>/dev/null) product=$(cat "$_d/product" 2>/dev/null)"
    done
    echo "=== AUDIO TUNING / BT ==="
    echo "ro.audio.usb.period_us=$(getprop ro.audio.usb.period_us)"
    echo "ro.hardware.audio.tinyalsa.period_count=$(getprop ro.hardware.audio.tinyalsa.period_count)"
    echo "ro.hardware.audio.tinyalsa.host_latency_ms=$(getprop ro.hardware.audio.tinyalsa.host_latency_ms)"
    ls -la /dev/gbos_bt /dev/.gbos_bt_bridge /dev/.gbos_bt_hal 2>&1
    cat /proc/asound/card0/pcm0p/sub0/hw_params 2>&1 || true
    ps -A 2>/dev/null | grep -iE 'bt_bridge|bt_hal|bluetooth|audio-hal' || true
  } > "$AL/hw-postboot.txt" 2>&1
  /system/bin/dmesg > "$AL/android-dmesg.txt" 2>&1 || true
fi
HWEOF
  chmod 0755 /dev/.gbos_hw_init.sh

  _have_bt_hal=0
  if [ -f "$G/bt_hci_bridge" ] && [ -f "$G/android.hardware.bluetooth-service.cuttlefish" ]; then
    if cp "$G/bt_hci_bridge" /dev/.gbos_bt_bridge && \
       cp "$G/android.hardware.bluetooth-service.cuttlefish" /dev/.gbos_bt_hal; then
      chmod 0755 /dev/.gbos_bt_bridge /dev/.gbos_bt_hal
      cat > /dev/.gbos_bt_bridge.sh <<'BREOF'
#!/system/bin/sh
AL="$1"
[ -f /postinstall/gbos/gbos.cfg ] && . /postinstall/gbos/gbos.cfg 2>/dev/null || true
_OUT=/dev/null
[ "${LOGCAT_ENABLE:-0}" = "1" ] && [ -n "$AL" ] && [ -d "$AL" ] && _OUT="$AL/bt-bridge.log"
exec /dev/.gbos_bt_bridge 0 /dev/gbos_bt > "$_OUT" 2>&1
BREOF
      chmod 0755 /dev/.gbos_bt_bridge.sh
      cat > /dev/.gbos_bt_start.sh <<'BTEOF'
#!/system/bin/sh
AL="$1"
[ -f /postinstall/gbos/gbos.cfg ] && . /postinstall/gbos/gbos.cfg 2>/dev/null || true
_OUT=/dev/null
[ "${LOGCAT_ENABLE:-0}" = "1" ] && [ -n "$AL" ] && [ -d "$AL" ] && _OUT="$AL/bt-hal.log"
i=0
while [ $i -lt 40 ] && [ ! -e /dev/gbos_bt ]; do
  sleep 0.5
  i=$((i + 1))
done
if [ ! -e /dev/gbos_bt ]; then
  echo "gbos_bt_start: /dev/gbos_bt never appeared" > "$_OUT" 2>&1
  exit 1
fi
exec /dev/.gbos_bt_hal --serial /dev/gbos_bt > "$_OUT" 2>&1
BTEOF
      chmod 0755 /dev/.gbos_bt_start.sh
      _have_bt_hal=1
      log "hook: staged bt_hci_bridge + Cuttlefish BT AIDL HAL to /dev"
    else
      log "hook: failed to stage BT bridge binaries to /dev"
    fi
  fi

  cat > /dev/.gbos_display_probe.sh <<'DPEOF'
#!/system/bin/sh
AL="$1"
[ -n "$AL" ] && [ -d "$AL" ] || exit 0
export PATH=/system/bin:/system/xbin:/vendor/bin

# Wait for SurfaceFlinger, DisplayManagerService, and idle timer (1s) to settle
sleep 10

# Save raw eDP EDID binary (sysfs reports st_size=0, so read directly instead of testing -s)
for _edid in /sys/class/drm/card*-eDP-*/edid; do
  if [ -r "$_edid" ]; then
    cat "$_edid" > "$AL/edid.bin" 2>/dev/null || true
    if [ -s "$AL/edid.bin" ]; then
      break
    fi
    rm -f "$AL/edid.bin"
  fi
done

{
  echo "=== SEAMLESS EDP DRR ==="
  cat /sys/module/msm/parameters/seamless_edp_drr 2>&1 || true
  /system/bin/dmesg 2>&1 | grep -iE 'seamless|drr' || true

  echo "=== DRM SYSFS ==="
  ls -la /sys/class/drm/ 2>&1 || true
  for _c in /sys/class/drm/card[0-9]*-*; do
    [ -d "$_c" ] || continue
    echo "--- CONNECTOR: $_c ---"
    for _f in status enabled dpms modes vrr_capable; do
      if [ -r "$_c/$_f" ]; then
        echo "[$_f]"
        cat "$_c/$_f" 2>&1 || true
      fi
    done
    if [ -r "$_c/edid" ]; then
      _eh=$(od -An -tx1 -v "$_c/edid" 2>/dev/null || true)
      if [ -n "$_eh" ]; then
        echo "[edid_hex]"
        echo "$_eh"
      fi
    fi
  done

  echo "=== DEBUGFS MOUNT & DRI ==="
  if ! grep -q ' /sys/kernel/debug ' /proc/mounts 2>/dev/null; then
    mount -t debugfs none /sys/kernel/debug 2>&1 || true
  fi
  find /sys/kernel/debug/dri -maxdepth 3 2>&1 || true

  echo "=== DP_DEBUG ==="
  for _dp in $(find /sys/kernel/debug/dri -maxdepth 3 -name dp_debug 2>/dev/null); do
    echo "--- $_dp ---"
    cat "$_dp" 2>&1 || true
  done

  echo "=== DRI ATOMIC STATE ==="
  for _st in /sys/kernel/debug/dri/*/state; do
    [ -r "$_st" ] || continue
    echo "--- $_st ---"
    cat "$_st" 2>&1 || true
  done

  echo "=== REFRESH / DISPLAY PROPS ==="
  /system/bin/getprop 2>&1 | grep -iE 'surface_flinger|refresh|hwc|display|fps|frame_rate|vrr' || true

  echo "=== SETTINGS (refresh/rate/display) ==="
  for _ns in system global secure; do
    echo "--- settings $_ns ---"
    /system/bin/cmd settings list "$_ns" 2>&1 | grep -iE 'refresh|rate|display|frame|smooth' || true
  done

  echo "=== SF DISPLAY-ID & CMD DISPLAY ==="
  echo "--- SurfaceFlinger --display-id ---"
  /system/bin/dumpsys -t 15 SurfaceFlinger --display-id 2>&1 || true
  echo "--- cmd display get-displays ---"
  /system/bin/cmd display get-displays 2>&1 || true
} > "$AL/display-info.txt" 2>&1

/system/bin/dumpsys -t 15 SurfaceFlinger > "$AL/sf-dump.txt" 2>&1 || true
/system/bin/dumpsys -t 15 display > "$AL/display-dump.txt" 2>&1 || true
/system/bin/getprop > "$AL/android-props.txt" 2>&1 || true
/system/bin/dmesg > "$AL/android-dmesg.txt" 2>&1 || true
sync
exit 0
DPEOF
  chmod 0755 /dev/.gbos_display_probe.sh

  cat > /tmp/gbos_logger.rc <<EOF
# gbos: lightweight filtered logcat + one-shot A16 hardware init (no global sync loop)
service gbos_logcat /system/bin/logcat -b main -b system -b crash -v threadtime -f $_AL/android-logcat.txt -r 4096 -n 2 drmhwc:S MESA:S auditd:S PowerManagerService:I android.system.suspend-service:I *:W
    user root
    group root log
    seclabel u:r:init:s0
    disabled

service gbos_hw_init /system/bin/sh /dev/.gbos_hw_init.sh $_AL
    user root
    group root system audio
    seclabel u:r:init:s0
    oneshot
    disabled

service gbos_display_probe /system/bin/sh /dev/.gbos_display_probe.sh $_AL
    user root
    group root system graphics
    seclabel u:r:init:s0
    oneshot
    disabled

on early-init
    setprop log.tag.drmhwc E
    setprop log.tag.MESA E
    # Built-in Speaker uses profile_fill_builtin_device_info: period_size = (multiplier * burst) / period_count
    # (defaults 1 / 4 produce sub-10ms periods below q6apm-dai's 480-frame DSP step)
    setprop ro.hardware.audio.tinyalsa.period_count 6
    setprop ro.hardware.audio.tinyalsa.period_size_multiplier 6
    setprop ro.hardware.audio.tinyalsa.host_latency_ms 0
    # USB audio devices use profile_read_device_info / profile_get_period_size
    setprop ro.audio.usb.period_us 20000

on early-fs
    chmod 0666 /dev/block/by-name/misc
    chmod 0666 /dev/wlan
    chmod 0666 /dev/kvm
    chmod 0666 /dev/vhost-vsock

on post-fs
    chmod 0666 /dev/block/by-name/misc
    chmod 0666 /dev/wlan
    chmod 0666 /dev/kvm
    chmod 0666 /dev/vhost-vsock
    chown system system /sys/class/leds/asus::kbd_backlight/brightness
    chmod 0666 /sys/class/leds/asus::kbd_backlight/brightness

on boot
    chmod 0666 /dev/wlan
    chmod 0666 /dev/kvm
    chmod 0666 /dev/vhost-vsock
    chown system system /sys/class/leds/asus::kbd_backlight/brightness
    chmod 0666 /sys/class/leds/asus::kbd_backlight/brightness
    start gbos_hw_init
EOF
  if [ "${LOGCAT_ENABLE:-0}" = "1" ]; then
    cat >> /tmp/gbos_logger.rc <<EOF

on post-fs
    start gbos_logcat

on boot
    start gbos_logcat

on property:sys.boot_completed=1
    exec - root root -- /system/bin/sh -c "/system/bin/getprop > $_AL/android-props.txt 2>&1; /system/bin/dmesg > $_AL/android-dmesg.txt 2>&1"
    start gbos_display_probe
EOF
  fi
  if [ "$_have_bt_hal" = 1 ]; then
    cat >> /tmp/gbos_logger.rc <<EOF

service gbos_bt_bridge /system/bin/sh /dev/.gbos_bt_bridge.sh $_AL
    user root
    group root bluetooth net_bt net_bt_admin system
    seclabel u:r:init:s0
    oneshot
    disabled

service gbos_bt_hal /system/bin/sh /dev/.gbos_bt_start.sh $_AL
    user root
    group root bluetooth net_bt net_bt_admin system
    seclabel u:r:init:s0
    oneshot
    disabled

on boot
    start gbos_bt_bridge
    start gbos_bt_hal
EOF
  fi
  mount --bind /tmp/gbos_logger.rc "$_logrc_slot" 2>/dev/null \
    && log "hook: installed Android hw_init (logcat=${LOGCAT_ENABLE:-0}, cpu_profile=${CPU_PROFILE:-balanced})" \
    || log "hook: Android hw_init rc install FAILED"
fi

# Hide incompatible stock 6.18 .ko modules from ueventd / init-insmod-sh (our 7.3.10 modules live in gbos/modules.erofs)
for _md in /new/vendor_dlkm/lib/modules /new/system_dlkm/lib/modules /new/vendor/lib/modules; do
  [ -d "$_md" ] && mount -t tmpfs -o ro,mode=0755 tmpfs "$_md" 2>/dev/null && log "hook: masked stock 6.18 modules at $_md" || true
done

# Always sanitize fstab.android-desktop (protect GBOS_ESP FAT32 & internal Windows NVMe, skip absent QTI partitions and already-mounted /data)
if [ -n "${ESP_DEV:-}" ]; then
  _esp_name=${ESP_DEV##*/}
  _parent_dir=$(readlink -f "/sys/class/block/$_esp_name/.." 2>/dev/null || true)
  _parent_name=${_parent_dir##*/}
  if [ -n "$_parent_name" ]; then
    log "hook: ESP resides on $_parent_name ($_esp_name)"
  fi
fi
for _fs in /new/vendor/etc/fstab.*; do
  [ -f "$_fs" ] || continue
  _fb=$(basename "$_fs")
  _ft="/tmp/$_fb"
  if [ "$_fb" = "fstab.android-desktop" ]; then
    sed \
      -e '/voldmanaged=usb/s/^/#gbos-esp-guard# /' \
      -e '/^[^#]*\/nvme\/nvme\[1-9\][^[:space:]]*[[:space:]].*voldmanaged=/d' \
      -e '/^\/dev\/block\/by-name\/\(persist\|modem\|dsp\|bluetooth\)[[:space:]]/s/^/#gbos-absent-qti# /' \
      -e 's#^/dev/block/by-name/userdata[[:space:]][[:space:]]*#LABEL=gbos-data-mounted-by-stage0 #' \
      "$_fs" > "$_ft"
    if mount --bind "$_ft" "$_fs" 2>/dev/null; then
      log "hook: applied fstab overlay on $_fs (USB/NVMe guards, absent QTI partitions & duplicate userdata skipped)"
    else
      log "hook: fstab overlay FAILED on $_fs"
    fi
  elif grep -q 'voldmanaged=usb' "$_fs" 2>/dev/null; then
    sed '/voldmanaged=usb/s/^/#gbos-esp-guard# /' "$_fs" > "$_ft"
    mount --bind "$_ft" "$_fs" 2>/dev/null && log "hook: guarded vold USB rule in $_fs" || true
  fi
done

# Save hardware inventory for troubleshooting (opt-in via LOGCAT_ENABLE=1)
if [ "${LOGCAT_ENABLE:-0}" = "1" ] && [ -n "${L:-}" ] && [ -d "$L" ]; then
  {
    echo "=== UNAME ==="; uname -a
    echo "=== CMDLINE ==="; cat /proc/cmdline
    echo "=== MODULES ==="; lsmod 2>/dev/null || cat /proc/modules
    echo "=== DRM ==="; ls -la /sys/class/drm/ /dev/dri/ 2>/dev/null
    for _c in /sys/class/drm/card[0-9]*; do
      [ -d "$_c" ] || continue
      echo "  $_c -> driver=$(readlink "$_c/device/driver" 2>/dev/null)"
    done
    echo "=== NET ==="; ls -la /sys/class/net/ 2>/dev/null
    echo "=== INPUT ==="; cat /proc/bus/input/devices 2>/dev/null
    echo "=== SOUND ==="; cat /proc/asound/cards 2>/dev/null
    echo "=== BLOCK ==="; ls -la /dev/block/ /sys/class/block/ 2>/dev/null
    echo "=== MOUNTS ==="; cat /proc/mounts
  } > "$L/hwdetect.txt" 2>&1
  log "hook: wrote $L/hwdetect.txt"
fi

# Optional stage0 s2idle self-test (set STAGE0_PM_TRACE=1 in /gbos/gbos.cfg; off by default)
if [ "${STAGE0_PM_TRACE:-0}" = "1" ]; then
  log "hook: STAGE0_PM_TRACE=1 -> running stage0 s2idle test (pm_test=${STAGE0_PM_TEST:-platform})"
  for _df in /sys/class/devfreq/ddr /sys/class/devfreq/ddr-qos /sys/class/devfreq/llcc; do
    [ -w "$_df/polling_interval" ] && echo 0 > "$_df/polling_interval" 2>/dev/null || true
  done
  for _wp in /sys/bus/pci/devices/0004:00:00.0 /sys/bus/pci/devices/0004:01:00.0; do
    [ -w "$_wp/power/wakeup" ] && echo disabled > "$_wp/power/wakeup" 2>/dev/null || true
  done
  for _ud in /sys/bus/platform/devices/a400000.usb /sys/bus/platform/devices/a600000.usb /sys/bus/platform/devices/a800000.usb; do
    [ -w "$_ud/power/control" ] && echo auto > "$_ud/power/control" 2>/dev/null || true
    [ -w "$_ud/power/autosuspend_delay_ms" ] && echo 200 > "$_ud/power/autosuspend_delay_ms" 2>/dev/null || true
  done
  echo s2idle > /sys/power/mem_sleep 2>/dev/null || true
  echo "${STAGE0_PM_TEST:-platform}" > /sys/power/pm_test 2>/dev/null || true
  sync
  sleep 2
  echo mem > /sys/power/state 2>&1 || true
  echo none > /sys/power/pm_test 2>/dev/null || true
  log "hook: STAGE0_PM_TRACE survived! Continuing normal boot..."
fi
