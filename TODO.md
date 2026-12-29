# TODO & Known Issues

Tracked polish items and open engineering tasks for **Googlebook OS on Snapdragon X2 Elite (`glymur`)** (tested on ASUS Zenbook A16 `UX3607OA`).

## Sleep & Power Management (`s2idle`)
- [ ] **Side LED blinking during `s2idle`:** Real `s2idle` sleep and lid-open wake (~0.57 s to lockscreen) work cleanly with `unsynced_count=0`, but the ASUS EC side power LED continues blinking while asleep (even with Wi-Fi and Bluetooth toggled off in Android).
  - Verify overnight battery drain and inspect `/sys/kernel/debug/qcom_stats` (`APSS`, `CXSD`, `AOSD`, `DDR` collapse counters) after a closed-lid sleep cycle.
  - Check whether `bt_hci_bridge` holding `hci0` (`HCI_CHANNEL_USER` on UART14 `a98000.serial`) prevents `bi_tcxo` release / `CXSD` collapse even when Android toggles Bluetooth off, and port FixItFoundry's `rfkill` soft-block/unblock across suspend if needed.
  - Inspect `asus_glymur_ec` `MODERN_STANDBY_ENTER` (`0x23 -> 0x07`) behavior vs. Ubuntu's EC LED turn-off sequence.
- [x] **Rebase & persist kernel config onto FixItFoundry `7.3.10`:** Saved as [`configs/gbos-on-fixitfoundry.config`](configs/gbos-on-fixitfoundry.config) (48-bit VA/PA, `LPA2=n`, `PREEMPT_LAZY`, `NO_HZ_FULL`, `IOMMU_DEFAULT_DMA_LAZY`, `MODVERSIONS=y`, `IKCONFIG_PROC=y`, `HID_BATTERY_STRENGTH=n`), fixing lid-close `s2idle` cleanly alongside pre-root DSP startup and preloaded WPA2/WPA3 crypto modules.

## Hardware & Drivers
- [ ] **Webcam (`OV02C10` / `qcom-camss`):** Deferred — requires wiring the V4L2/libcamera pipeline into Android's Camera2/External Camera HAL.
- [ ] **Persistent RTC epoch offset:** `rtc-pm8xxx` / `rtc-qcom-glink` are read-only (intentionally, to protect dual-boot Windows clocks); persist the last NTP offset on `/gbos/` so early-boot timestamps before Wi-Fi/NTP don't start at 1970 and `alarmtimer` doesn't return `-22` on the first pre-NTP suspend.
- [ ] **3.5 mm headphone jack (`WCD9378` SDCA):** Verify automatic speaker ↔ headphone switching and microphone capture.

## Android Integration & Polish
- [x] **Chrome on `github.com` crashing SystemUI / returning to lockscreen:** Fixed by adding multi-plane (1–4) YUV (`NV12`/`YV12`) support to Mesa's `u_gralloc_vm_mapper5.cpp` and overlaying patched `libEGL_mesa.so` + `vulkan.freedreno.so` in `bootkit/hook.sh`.
- [ ] **Phone Streaming / Taskbar cleanup:** Stock Phone Streaming expects a Chromebook/Googlebook GSC/Nearby flow; investigate hiding or disabling the taskbar Phone button (or optional root/overlay toggle).
- [ ] **SELinux `unlabeled` xattrs on `vendor_a`:** Preserve SELinux file contexts in `scripts/build_vendor_a16.py` so `vendor_a` doesn't generate `unlabeled` AVC audit spam in permissive mode.
- [ ] **Turnip Vulkan desktop mode (`VULKAN_DESKTOP=1`):** Validate stability of Turnip Vulkan HWUI/RenderEngine vs. the current Freedreno GLES default.
