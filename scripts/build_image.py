#!/usr/bin/env python3
"""Assemble dist/gbos-zenbook-a16-17068098.img (flashable sparse GPT image) and dist/gbos-a16-bootkit.tar.gz.

Pure userspace (no root/losetup mounts required): uses mtools (mformat/mmd/mcopy),
mkfs.ext4 -d, and sgdisk.

Partitions (1 MiB aligned):
  p1  GBOS_ESP    1024 MiB   FAT32 (type EF00)  EFI/BOOT/BOOTAA64.EFI, loader/, Image, initramfs, DTB, gbos/
  p2  GBOS_SUPER  exact size raw   (type 8300)  build/super.img
  p3  GBOS_META     64 MiB   ext4  (type 8300)  Android /metadata (-O ^encrypt,^metadata_csum)
  p4  GBOS_DATA   4096 MiB   ext4  (type 8300)  Android /data (sparse, expand with scripts/grow_data.sh)
"""
import os, shutil, subprocess, sys, tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build'
DIST = ROOT / 'dist'
DIST.mkdir(parents=True, exist_ok=True)

SECTOR = 512
MIB = 1 << 20
def align_mib(n):
    return ((n + MIB - 1) // MIB) * MIB

def run(cmd, **kw):
    print('+', ' '.join(str(c) for c in cmd), flush=True)
    subprocess.run([str(c) for c in cmd], check=True, **kw)

def main():
    super_img = BUILD / 'super.img'
    super_layout = BUILD / 'super.layout'
    kernel_img = BUILD / 'linux-obj/arch/arm64/boot/Image'
    dtb_img = BUILD / 'linux-obj/arch/arm64/boot/dts/qcom/glymur-asus-zenbook-a16-ux3607oa.dtb'
    initrd_img = BUILD / 'initramfs-stage0.cpio.gz'
    sdboot_efi = BUILD / 'boot-tools/sdboot/usr/lib/systemd/boot/efi/systemd-bootaa64.efi'
    kmod_root = BUILD / 'kernel/modules'
    fw_root = BUILD / 'firmware'
    tweaks_root = ROOT / 'upstream/zenbook-a16-linux/tweaks'

    for p in (super_img, super_layout, kernel_img, dtb_img, initrd_img, sdboot_efi):
        assert p.is_file(), f'missing required build artifact: {p}'

    # 1. Stage ESP directory tree
    esp_stage = BUILD / 'esp-stage'
    if esp_stage.exists():
        shutil.rmtree(esp_stage)
    (esp_stage / 'EFI/BOOT').mkdir(parents=True)
    (esp_stage / 'loader/entries').mkdir(parents=True)
    (esp_stage / 'gbos/logs').mkdir(parents=True)

    shutil.copy2(sdboot_efi, esp_stage / 'EFI/BOOT/BOOTAA64.EFI')
    shutil.copy2(ROOT / 'bootkit/loader.conf', esp_stage / 'loader/loader.conf')
    for f in (ROOT / 'bootkit/entries').glob('*.conf'):
        shutil.copy2(f, esp_stage / 'loader/entries' / f.name)

    shutil.copy2(kernel_img, esp_stage / 'Image')
    shutil.copy2(initrd_img, esp_stage / 'initramfs-stage0.cpio.gz')
    shutil.copy2(dtb_img, esp_stage / 'glymur-asus-zenbook-a16-ux3607oa.dtb')

    shutil.copy2(ROOT / 'bootkit/gbos.cfg', esp_stage / 'gbos/gbos.cfg')
    shutil.copy2(ROOT / 'bootkit/hook.sh', esp_stage / 'gbos/hook.sh')
    shutil.copy2(super_layout, esp_stage / 'gbos/super.layout')

    if (kmod_root / 'lib/modules').is_dir():
        mod_stage = BUILD / 'modules-erofs-stage'
        if mod_stage.exists():
            shutil.rmtree(mod_stage)
        shutil.copytree(kmod_root / 'lib/modules', mod_stage, symlinks=False,
                        ignore=shutil.ignore_patterns('build', 'source'))
        mkfs_erofs = ROOT / 'tools/erofs-utils/bin/mkfs.erofs'
        mods_erofs = esp_stage / 'gbos/modules.erofs'
        run([mkfs_erofs, '-zlz4hc', '-T1230768000', mods_erofs, mod_stage])
        print(f'Packed kernel modules -> {mods_erofs} ({mods_erofs.stat().st_size / MIB:.1f} MiB)')
    if fw_root.is_dir():
        shutil.copytree(fw_root, esp_stage / 'gbos/firmware', symlinks=False)
    if tweaks_root.is_dir():
        shutil.copytree(tweaks_root, esp_stage / 'gbos/tweaks', symlinks=False)

    # Check for FAT32 case-insensitive collisions before invoking mcopy
    collisions = []
    for d, dirs, files in os.walk(esp_stage):
        seen = {}
        for name in dirs + files:
            low = name.lower()
            if low in seen:
                collisions.append((d, seen[low], name))
            seen[low] = name
    if collisions:
        raise RuntimeError(f'FAT32 case collisions in esp_stage: {collisions[:10]}')

    # Calculate ESP total size (+ headroom for logs)
    esp_used = sum(f.stat().st_size for f in esp_stage.rglob('*') if f.is_file())
    esp_mib = max(1024, (esp_used // MIB) + 256)
    print(f'ESP payload: {esp_used / MIB:.1f} MiB -> allocating {esp_mib} MiB FAT32 partition')

    # 2. Build lightweight bootkit tarball (ESP tree + flashing scripts)
    bootkit_tgz = DIST / 'gbos-a16-bootkit.tar.gz'
    with tarfile.open(bootkit_tgz, 'w:gz') as tf:
        tf.add(esp_stage, arcname='esp')
        tf.add(ROOT / 'scripts/flash_external_ssd.sh', arcname='scripts/flash_external_ssd.sh')
        tf.add(ROOT / 'scripts/grow_data.sh', arcname='scripts/grow_data.sh')
        tf.add(ROOT / 'bootkit/ashmem_test.c', arcname='src/ashmem_test.c')
    print(f'Wrote {bootkit_tgz} ({bootkit_tgz.stat().st_size / MIB:.1f} MiB)')

    # 3. Create FAT32 ESP image using mformat + mcopy
    esp_img = BUILD / 'esp.img'
    esp_img.unlink(missing_ok=True)
    with open(esp_img, 'wb') as f:
        f.truncate(esp_mib * MIB)
    run(['mformat', '-i', esp_img, '-F', '-v', 'GBOS_ESP', '::'])
    for item in sorted(esp_stage.iterdir()):
        run(['mcopy', '-i', esp_img, '-s', '-m', str(item), '::/' + item.name])

    # 4. Create ext4 metadata (64 MiB) and userdata (4 GiB sparse) images without encryption feature
    meta_mib = 64
    meta_img = BUILD / 'metadata.img'
    meta_img.unlink(missing_ok=True)
    meta_dir = BUILD / 'empty-meta'
    meta_dir.mkdir(exist_ok=True)
    with open(meta_img, 'wb') as f:
        f.truncate(meta_mib * MIB)
    run(['mkfs.ext4', '-q', '-F', '-L', 'GBOS_META', '-O', '^encrypt,^metadata_csum',
         '-d', meta_dir, meta_img])

    data_mib = 4096
    data_img = BUILD / 'userdata.img'
    data_img.unlink(missing_ok=True)
    data_dir = BUILD / 'empty-data'
    data_dir.mkdir(exist_ok=True)
    with open(data_img, 'wb') as f:
        f.truncate(data_mib * MIB)
    run(['mkfs.ext4', '-q', '-F', '-L', 'GBOS_DATA', '-O', '^encrypt,^metadata_csum',
         '-E', 'root_owner=1000:1000', '-d', data_dir, data_img])

    # 5. Compute GPT layout (1 MiB aligned, 1 MiB backup GPT tail)
    super_bytes = align_mib(super_img.stat().st_size)
    p1_start = 1 * MIB
    p1_size = esp_mib * MIB
    p2_start = p1_start + p1_size
    p2_size = super_bytes
    p3_start = p2_start + p2_size
    p3_size = meta_mib * MIB
    p4_start = p3_start + p3_size
    p4_size = data_mib * MIB
    total_bytes = p4_start + p4_size + 1 * MIB

    out_img = DIST / 'gbos-zenbook-a16-17068098.img'
    out_img.unlink(missing_ok=True)
    print(f'Assembling sparse GPT image: {out_img} ({total_bytes / (1<<30):.2f} GiB logical)')
    with open(out_img, 'wb') as out:
        out.truncate(total_bytes)

    def write_at(offset, src_path):
        print(f'  writing {src_path.name} @ sector {offset // SECTOR} ({src_path.stat().st_size / MIB:.1f} MiB)...', flush=True)
        with open(out_img, 'r+b') as out, open(src_path, 'rb') as src:
            out.seek(offset)
            while True:
                buf = src.read(8 << 20)
                if not buf:
                    break
                # Keep hole-sparseness for all-zero 8 MiB chunks
                if not any(buf):
                    out.seek(len(buf), os.SEEK_CUR)
                else:
                    out.write(buf)

    write_at(p1_start, esp_img)
    write_at(p2_start, super_img)
    write_at(p3_start, meta_img)
    write_at(p4_start, data_img)

    # 6. Write GPT partition table with explicit names and types
    s = lambda b: b // SECTOR
    run(['sgdisk', '-Z', out_img])
    run(['sgdisk',
         f'-n1:{s(p1_start)}:{s(p1_start + p1_size) - 1}', '-t1:EF00', '-c1:GBOS_ESP',
         f'-n2:{s(p2_start)}:{s(p2_start + p2_size) - 1}', '-t2:8300', '-c2:GBOS_SUPER',
         f'-n3:{s(p3_start)}:{s(p3_start + p3_size) - 1}', '-t3:8300', '-c3:GBOS_META',
         f'-n4:{s(p4_start)}:{s(p4_start + p4_size) - 1}', '-t4:8300', '-c4:GBOS_DATA',
         '-p', out_img])
    print(f'SUCCESS: {out_img}')
    run(['ls', '-lh', out_img, bootkit_tgz])

if __name__ == '__main__':
    main()
