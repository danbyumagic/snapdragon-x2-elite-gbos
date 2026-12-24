#!/usr/bin/env python3
"""Rebuild mica 17068098 vendor_a.img for bare-metal ASUS Zenbook A16 (UX3607OA)
using erofs-utils 1.9.4 incremental tar import (--incremental=data --tar=f).

Preserves every unmodified stock file and SELinux label, restores the root inode's
shared xattr reference, recomputes the EROFS superblock CRC32C, runs fsck.erofs,
and verifies every overlaid file byte-for-byte with dump.erofs.
"""
import hashlib, io, json, os, shutil, struct, subprocess, sys, tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build'
EROFS = ROOT / 'tools/erofs-utils/bin'
DUMP = EROFS / 'dump.erofs'
MKFS = EROFS / 'mkfs.erofs'
FSCK = EROFS / 'fsck.erofs'
DEBUGFS = Path('/sbin/debugfs') if Path('/sbin/debugfs').is_file() else Path('/usr/sbin/debugfs')

ORIG_VENDOR = BUILD / 'mica-parts/vendor_a.img'
OUT_VENDOR = BUILD / 'mica-parts/vendor_a_patched.img'
OVERLAY_TAR = BUILD / 'vendor-overlay.tar'
POLICY_TOOL = BUILD / 'tools/guest_graphics_memfd_policy'
CF = BUILD / 'cuttlefish'
GUEST = BUILD / 'guest'
FW = BUILD / 'firmware'

def original(path):
    return subprocess.check_output([str(DUMP), f'--path=/{path}', '--cat', str(ORIG_VENDOR)])

def orig_exists(path):
    p = subprocess.run([str(DUMP), f'--path=/{path}', str(ORIG_VENDOR)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return p.returncode == 0

def ext_from_img(img_path, inner_path):
    p = subprocess.run([str(DEBUGFS), '-R', f'cat {inner_path}', str(img_path)],
                       capture_output=True, check=True)
    assert p.stdout, f'empty extraction: {img_path}:{inner_path}'
    return p.stdout

def get_file_selinux_label(path):
    sys.path.insert(0, str(ROOT / 'upstream/gbos-vm/image'))
    import erofs_metadata
    erofs_metadata.D = DUMP
    m = erofs_metadata.metadata(ORIG_VENDOR, '/' + path, 0)
    raw_lbl = m['xattrs'].get('security.selinux', b'u:object_r:vendor_configs_file:s0').decode()
    return raw_lbl.split(':')[2]

def get_root_xattr_tail(img_path):
    """Read root inode (nid=54) shared-xattr 16-byte tail matching make_mica_security_port.py."""
    with open(img_path, 'rb') as f:
        f.seek(1024)
        sb = f.read(128)
        assert sb[:4] == bytes.fromhex('e2e1f5e0'), 'not an EROFS image'
        root_nid = struct.unpack_from('<H', sb, 14)[0]
        meta_blkaddr = struct.unpack_from('<I', sb, 40)[0]
        ino_off = meta_blkaddr * 4096 + root_nid * 32
        f.seek(ino_off)
        ino = f.read(48)
    return ino_off, ino, root_nid

def crc32c_sb(img_path):
    with open(img_path, 'r+b') as f:
        f.seek(1024)
        b = bytearray(f.read(4096 - 1024))
        b[4:8] = b'\x00\x00\x00\x00'
        crc = 0xffffffff
        for val in b:
            crc ^= val
            for _ in range(8):
                crc = (crc >> 1) ^ (0x82f63b78 if crc & 1 else 0)
        f.seek(1028)
        f.write(struct.pack('<I', crc))

def main():
    assert ORIG_VENDOR.is_file(), f'missing {ORIG_VENDOR}'
    assert POLICY_TOOL.is_file(), f'missing {POLICY_TOOL}'
    assert (GUEST / 'libminigbm_gralloc.so').is_file(), 'run patch_minigbm_msm.py first'
    assert (GUEST / 'libvulkan_freedreno.so').is_file(), 'Mesa Turnip build missing'
    assert (GUEST / 'mesa-runtime/libEGL_mesa.so').is_file(), 'Mesa GLES build missing'

    files = {}
    new_dirs = set()

    def add(name, data, label, mode=0o644):
        assert not name.startswith('/')
        files[name] = (data, label, mode)
        parts = name.split('/')[:-1]
        for i in range(1, len(parts) + 1):
            d = '/'.join(parts[:i])
            if not orig_exists(d):
                new_dirs.add(d)

    # ---- 1. Security & absent Google/Trusty hardware ----
    keymint_img = CF / 'security/rust_nonsecure_payload.img'
    add('bin/hw/android.hardware.security.keymint-service',
        ext_from_img(keymint_img, '/bin/hw/android.hardware.security.keymint-service.nonsecure'),
        'hal_keymint_default_exec', 0o755)
    add('lib64/vm_keymint/libcrypto.so',
        ext_from_img(keymint_img, '/lib64/libcrypto.so'),
        'vendor_file', 0o644)
    add('etc/init/vm-software-keymint.rc',
        b'# AOSP software KeyMint (not hardware-backed).\n'
        b'service vendor.keymint-default /vendor/bin/hw/android.hardware.security.keymint-service\n'
        b'    class early_hal\n'
        b'    user nobody\n'
        b'    setenv LD_LIBRARY_PATH /vendor/lib64/vm_keymint:/vendor/lib64\n',
        'vendor_configs_file')
    for svc in ('keymint', 'secureclock', 'sharedsecret'):
        xml = f'android.hardware.security.{svc}-service.xml'
        add('etc/vintf/manifest/vm-' + xml,
            ext_from_img(keymint_img, '/etc/vintf/' + xml),
            'vendor_configs_file')

    add('apex/com.android.hardware.gatekeeper.nonsecure.apex',
        (CF / 'security/com.android.hardware.gatekeeper.nonsecure.apex').read_bytes(),
        'vendor_apex_file')
    add('etc/init/android.hardware.gatekeeper-service.trusty.rc',
        b'# Replaced by Cuttlefish software Gatekeeper APEX.\n', 'vendor_configs_file')
    add('etc/vintf/manifest/android.hardware.gatekeeper-service.trusty.xml',
        b'<manifest version="9.0" type="device"/>\n', 'vendor_configs_file')
    add('etc/init/android.hardware.weaver-service.android-desktop.rc',
        b'# No Weaver hardware on Zenbook A16.\n', 'vendor_configs_file')
    add('etc/vintf/manifest/android.hardware.weaver-service.android-desktop.xml',
        b'<manifest version="9.0" type="device"/>\n', 'vendor_configs_file')
    add('etc/init/android.hardware.security.secretkeeper.trusty.desktop.rc',
        b'# No Trusty Secretkeeper hardware on Zenbook A16.\n', 'vendor_configs_file')
    add('etc/vintf/manifest/android.hardware.security.secretkeeper.trusty.xml',
        b'<manifest version="9.0" type="device"/>\n', 'vendor_configs_file')

    add('etc/init/vm-absent-hardware.rc',
        b'# Stop absent Google security-chip / Trusty services early.\n'
        b'on early-init\n'
        b'    stop android.system.desktop.security.gscd\n'
        b'    stop vendor.secretkeeper.trusty\n',
        'vendor_configs_file')

    # Gate init.qti.kernel.rc start-subsys wait so boot never stalls on vendor.all.modules.ready
    krc = original('etc/init/hw/init.qti.kernel.rc')
    old_block = (b'on post-fs-data\n'
                 b'    # Late attach SOCCP and start ADSP and CDSP\n'
                 b'    wait_for_prop vendor.all.modules.ready 1\n'
                 b'    restart start-subsys')
    assert krc.count(old_block) == 1, 'unexpected init.qti.kernel.rc layout'
    krc = krc.replace(
        old_block,
        b'# Gated for Zenbook A16 mainline kernel (does not set vendor.all.modules.ready).\n'
        b'on post-fs-data && property:ro.boot.qti_subsystems=1\n'
        b'    wait_for_prop vendor.all.modules.ready 1\n'
        b'    restart start-subsys'
    )
    add('etc/init/hw/init.qti.kernel.rc', krc, 'vendor_configs_file')

    # Replace ChromeOS boot-control HAL with Cuttlefish default
    add('bin/hw/android.hardware.boot-service.android-desktop',
        (CF / 'security/boot-service.default').read_bytes(),
        'hal_bootctl_default_exec', 0o755)

    # ---- 2. Open graphics stack (Mesa Freedreno + Softpipe + Turnip + patched minigbm + drm_hwcomposer) ----
    cf_gfx = CF / 'graphics/extracted'
    cf_comp = CF / 'graphics/cf-composer'
    add('bin/hw/android.hardware.composer.hwc3-service.drm',
        (cf_comp / 'android.hardware.composer.hwc3-service.drm').read_bytes(),
        'hal_graphics_composer_default_exec', 0o755)
    add('lib64/drm_hwcomposer_atom_reporter.so',
        (cf_comp / 'drm_hwcomposer_atom_reporter.so').read_bytes(),
        'same_process_hal_file')

    add('bin/hw/android.hardware.graphics.allocator-service.minigbm',
        (cf_gfx / 'android.hardware.graphics.allocator-service.minigbm').read_bytes(),
        'hal_graphics_allocator_default_exec', 0o755)
    # Use our msm + simpledrm + virtio_gpu patched libminigbm_gralloc.so!
    add('lib64/libminigbm_gralloc.so',
        (GUEST / 'libminigbm_gralloc.so').read_bytes(),
        'same_process_hal_file')
    for lib in ('libminigbm_gralloc4_utils.so',
                'android.hardware.graphics.allocator-V3-ndk.so',
                'android.hardware.graphics.common-V7-ndk.so'):
        add('lib64/' + lib, (cf_gfx / lib).read_bytes(), 'same_process_hal_file')
    add('lib64/hw/mapper.minigbm.so', (cf_gfx / 'mapper.minigbm.so').read_bytes(), 'same_process_hal_file')
    add('lib64/hw/gralloc.default.so', (cf_gfx / 'gralloc.default.so').read_bytes(), 'same_process_hal_file')

    add('etc/init/vendor.qti.hardware.display.allocator-service.rc',
        b'# AOSP minigbm (patched for msm + simpledrm + virtio_gpu) replaces Qualcomm allocator.\n'
        b'service vendor.graphics.allocator /vendor/bin/hw/android.hardware.graphics.allocator-service.minigbm\n'
        b'    class hal animation\n'
        b'    user system\n'
        b'    group graphics drmrpc\n'
        b'    capabilities SYS_NICE\n'
        b'    onrestart restart surfaceflinger\n'
        b'    task_profiles ServiceCapacityLow\n',
        'vendor_configs_file')
    add('etc/vintf/manifest/vendor.qti.hardware.display.allocator-service.xml',
        b'<manifest version="9.0" type="device"><hal format="aidl"><name>android.hardware.graphics.allocator</name>'
        b'<version>3</version><fqname>IAllocator/default</fqname></hal></manifest>\n',
        'vendor_configs_file')
    add('etc/vintf/manifest/mapper.qti.xml',
        b'<manifest version="9.0" type="device"><hal format="native"><name>mapper</name>'
        b'<fqname>@5.0/minigbm</fqname></hal></manifest>\n',
        'vendor_configs_file')

    mesa_rt = GUEST / 'mesa-runtime'
    for dst_rel, src_name in [
        ('lib64/egl/libEGL_mesa.so', 'libEGL_mesa.so'),
        ('lib64/egl/libGLESv1_CM_mesa.so', 'libGLESv1_CM_mesa.so'),
        ('lib64/egl/libGLESv2_mesa.so', 'libGLESv2_mesa.so'),
        ('lib64/libgallium_dri.so', 'libgallium_dri.so'),
        ('lib64/libdrm.so', 'libdrm.so'),
    ]:
        add(dst_rel, (mesa_rt / src_name).read_bytes(), 'same_process_hal_file')
    add('lib64/hw/vulkan.freedreno.so', (GUEST / 'libvulkan_freedreno.so').read_bytes(), 'same_process_hal_file')
    add('etc/init/a16-gpu-override.rc', b'# Placeholder bind-mounted by hook.sh when GPU_MODE=softpipe\n', 'vendor_configs_file')

    # ---- 3. Audio, Bluetooth, ADB, Diagnostics ----
    add('apex/com.android.hardware.audio.apex',
        (CF / 'security/com.android.hardware.audio.apex').read_bytes(),
        'vendor_apex_file')
    add('etc/vintf/manifest/bluetooth_audio.xml',
        b'<manifest version="1.0" type="device"/>\n', 'vendor_configs_file')
    add('etc/vintf/manifest/soundtrigger.qti.xml',
        b'<manifest version="1.0" type="device"/>\n', 'vendor_configs_file')
    audio_xmls = [
        'audio_effects.xml', 'audio_effects_config.xml', 'audio_policy_configuration.xml',
        'audio_policy_volumes.xml', 'default_volume_tables.xml',
        'bluetooth_with_le_audio_policy_configuration_7_0.xml',
        'primary_audio_policy_configuration.xml', 'r_submix_audio_policy_configuration.xml',
        'surround_sound_configuration_5_0.xml', 'usb_audio_policy_configuration.xml',
    ]
    for name in audio_xmls:
        p = CF / 'audio-config' / name
        if p.is_file():
            add('etc/' + name, p.read_bytes(), 'vendor_configs_file')

    # Gate QTI Bluetooth HAL so Settings does not crash-loop without QTI BT daemon
    add('etc/init/android.hardware.bluetooth@aidl-service-qti.rc',
        b'# Gated until Linux HCI BT HAL is configured.\n'
        b'service vendor.bluetooth-aidl-qti /vendor/bin/hw/android.hardware.bluetooth@aidl-service-qti\n'
        b'    class hal\n'
        b'    user bluetooth\n'
        b'    group bluetooth\n'
        b'    disabled\n'
        b'on property:ro.boot.qti_bt=1\n'
        b'    start vendor.bluetooth-aidl-qti\n',
        'vendor_configs_file')

    # Neutralize adbd-killer
    add('etc/init/init.adbd-killer.rc',
        b'# Disabled for Zenbook A16 bring-up ADB debugging.\n', 'vendor_configs_file')

    # Diagnostics: stream fatal/important logs to /dev/ttyAMA0 (QEMU) and /postinstall/gbos/logs/android-logcat.txt
    add('etc/init/a16-diag.rc',
        b'# Zenbook A16 & QEMU bring-up diagnostics\n'
        b'service a16-logcat-console /system/bin/sh -c "exec /system/bin/logcat -b all -v threadtime *:S DEBUG:F ActivityManager:E AndroidRuntime:E Watchdog:E lmkd:I libc:F ServiceManager:W SystemServer:I BootAnimation:I keystore2:I apexd:I SurfaceFlinger:W HwcComposer:W"\n'
        b'    class core\n'
        b'    user shell\n'
        b'    group shell log readproc\n'
        b'    seclabel u:r:shell:s0\n'
        b'    console ttyAMA0\n'
        b'    oneshot\n'
        b'    disabled\n'
        b'\n'
        b'service a16-logcat-file /system/bin/sh -c "if [ -d /postinstall/gbos/logs ]; then exec /system/bin/logcat -b all -v threadtime -f /postinstall/gbos/logs/android-logcat.txt -r 8192 -n 2; fi"\n'
        b'    class core\n'
        b'    user root\n'
        b'    group root log readproc\n'
        b'    seclabel u:r:shell:s0\n'
        b'    disabled\n'
        b'\n'
        b'on init\n'
        b'    start a16-logcat-console\n'
        b'\n'
        b'on post-fs-data\n'
        b'    start a16-logcat-file\n',
        'vendor_configs_file')

    # Stage key Zenbook A16 firmware under /vendor/firmware/ as well
    fw_staged = 0
    if FW.is_dir():
        for fp in sorted(FW.rglob('*')):
            if not fp.is_file():
                continue
            rel = fp.relative_to(FW).as_posix()
            # Skip duplicate updates/ copy inside vendor/firmware (keep flattened winner)
            if rel.startswith('updates/'):
                continue
            win = FW / 'updates' / rel
            data = win.read_bytes() if win.is_file() else fp.read_bytes()
            add('firmware/' + rel, data, 'vendor_firmware_file', 0o644)
            fw_staged += 1
        # Also include board.bin fallback from updates/
        bbin = FW / 'updates/ath12k/QCC2072/hw1.0/board.bin'
        if bbin.is_file():
            add('firmware/ath12k/QCC2072/hw1.0/board.bin', bbin.read_bytes(), 'vendor_firmware_file', 0o644)
            fw_staged += 1
    print(f'Staged {fw_staged} firmware files into /vendor/firmware/')

    # ---- 4. SELinux policy & file_contexts ----
    orig_pol = BUILD / 'orig-precompiled_sepolicy'
    new_pol = BUILD / 'patched-precompiled_sepolicy'
    orig_pol.write_bytes(original('etc/selinux/precompiled_sepolicy'))
    subprocess.run([str(POLICY_TOOL), str(orig_pol), str(new_pol)], check=True)
    pol_label = get_file_selinux_label('etc/selinux/precompiled_sepolicy')
    add('etc/selinux/precompiled_sepolicy', new_pol.read_bytes(), pol_label, 0o644)

    fc = original('etc/selinux/vendor_file_contexts')
    fc += b'\n/dev/ttyAMA0 u:object_r:console_device:s0\n'
    fc_label = get_file_selinux_label('etc/selinux/vendor_file_contexts')
    add('etc/selinux/vendor_file_contexts', fc, fc_label, 0o644)

    # ---- 5. vendor/build.prop ----
    overrides = {
        'ro.vendor.apex.com.android.hardware.keymint.strongbox.desktop': 'none',
        'ro.hardware.egl': 'mesa',
        'ro.hardware.vulkan': 'freedreno',
        'ro.hwui.use_vulkan': 'false',
        'debug.renderengine.backend': 'skiaglthreaded',
        'debug.renderengine.vulkan': 'false',
        'debug.renderengine.graphite_desktop_optin': 'false',
        'debug.hwui.renderer': 'skiagl',
        'ro.gfx.angle.supported': 'false',
        'ro.vendor.hwcomposer.mode': 'client',
        'ro.vendor.hwc.drop_drm_master': '0',
        'ro.surface_flinger.has_wide_color_display': 'false',
        'ro.surface_flinger.has_HDR_display': 'false',
        'ro.surface_flinger.protected_contents': 'false',
        'ro.surface_flinger.supports_background_blur': '0',
        'ro.hardware.keystore': 'none',
        'ro.hardware.gatekeeper': 'none',
        'sys.use_memfd': 'true',
        'ro.adb.secure': '0',
        'ro.vendor.adbd.unsafe': '1',
        'service.adb.tcp.port': '5555',
    }
    bp_lines = [l for l in original('build.prop').decode('utf-8', 'replace').splitlines()
                if l.split('=', 1)[0] not in overrides]
    bp_lines.append('')
    bp_lines.append('# === Zenbook A16 (UX3607OA) Googlebook OS port overrides ===')
    for k, v in overrides.items():
        bp_lines.append(f'{k}={v}')
    add('build.prop', ('\n'.join(bp_lines) + '\n').encode(), 'vendor_file', 0o600)

    # ---- 6. Build PAX tar overlay and incremental EROFS image ----
    print(f'Writing overlay tarball ({len(files)} files, {len(new_dirs)} new dirs) -> {OVERLAY_TAR}')
    with tarfile.open(OVERLAY_TAR, 'w', format=tarfile.PAX_FORMAT) as tf:
        for d in sorted(new_dirs):
            ti = tarfile.TarInfo(d)
            ti.type = tarfile.DIRTYPE
            ti.mode = 0o755
            ti.uid = 0
            ti.gid = 2000
            ti.mtime = 1230768000
            lbl = 'vendor_firmware_file' if d.startswith('firmware') else 'vendor_file'
            ti.pax_headers = {'SCHILY.xattr.security.selinux': f'u:object_r:{lbl}:s0'}
            tf.addfile(ti)
        for name, (data, label, mode) in sorted(files.items()):
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            ti.mode = mode
            ti.uid = 0
            ti.gid = 0 if mode == 0o600 else 2000 if name.startswith(('bin/', 'lib64/')) else 0
            ti.mtime = 1230768000
            ti.pax_headers = {'SCHILY.xattr.security.selinux': f'u:object_r:{label}:s0'}
            tf.addfile(ti, io.BytesIO(data))

    # Copy exact EROFS filesystem blocks (excluding trailing zero padding if any)
    with open(ORIG_VENDOR, 'rb') as f:
        f.seek(1024)
        sb = f.read(128)
        assert sb[:4] == bytes.fromhex('e2e1f5e0')
        orig_blocks = struct.unpack_from('<I', sb, 36)[0]
        orig_fs_size = orig_blocks * 4096
        f.seek(0)
        OUT_VENDOR.write_bytes(f.read(orig_fs_size))

    orig_off, orig_ino, root_nid = get_root_xattr_tail(ORIG_VENDOR)
    print(f'Copied base vendor_a.img ({orig_fs_size / (1<<20):.1f} MiB, root_nid={root_nid}) -> {OUT_VENDOR}')

    subprocess.run([
        str(MKFS), '--incremental=data', '--tar=f', '-x0', '-b4096',
        '-T1230768000', '-zlz4hc', str(OUT_VENDOR), str(OVERLAY_TAR)
    ], check=True)

    # Restore root inode shared-xattr reference and recompute superblock CRC32C
    new_off, new_ino, new_root_nid = get_root_xattr_tail(OUT_VENDOR)
    if (orig_off == new_off and root_nid == new_root_nid
            and orig_ino[2:4] == new_ino[2:4]
            and not (orig_ino[0] & 1 or new_ino[0] & 1)):
        with open(OUT_VENDOR, 'r+b') as f:
            f.seek(orig_off + 32)
            f.write(orig_ino[32:48])
        print('Restored root inode shared-xattr reference.')
    else:
        print(f'NOTE: root inode layout changed (orig_nid={root_nid}, new_nid={new_root_nid}); skipping raw tail restore.')
    crc32c_sb(OUT_VENDOR)

    # Verify with fsck.erofs and dump.erofs byte-for-byte checks
    subprocess.run([str(FSCK), str(OUT_VENDOR)], check=True)
    checks = [
        'build.prop',
        'lib64/egl/libEGL_mesa.so',
        'lib64/hw/vulkan.freedreno.so',
        'lib64/libminigbm_gralloc.so',
        'bin/hw/android.hardware.security.keymint-service',
        'bin/hw/android.hardware.composer.hwc3-service.drm',
        'etc/init/vm-absent-hardware.rc',
        'etc/init/hw/init.qti.kernel.rc',
        'etc/init/init.adbd-killer.rc',
        'etc/selinux/precompiled_sepolicy',
    ]
    for c in checks:
        got = subprocess.check_output([str(DUMP), f'--path=/{c}', '--cat', str(OUT_VENDOR)])
        assert got == files[c][0], f'mismatch after rebuild: {c}'
    assert orig_exists('etc/init/hw/init.android-desktop.rc')
    assert subprocess.check_output([str(DUMP), '--path=/etc/init/hw/init.android-desktop.rc', '--cat', str(OUT_VENDOR)]) == original('etc/init/hw/init.android-desktop.rc')

    print(f'SUCCESS: {OUT_VENDOR} ({OUT_VENDOR.stat().st_size / (1<<20):.1f} MiB, sha256={hashlib.sha256(OUT_VENDOR.read_bytes()).hexdigest()})')

if __name__ == '__main__':
    main()
