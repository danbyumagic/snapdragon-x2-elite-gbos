#!/usr/bin/env python3
"""Patch Cuttlefish libminigbm_gralloc.so (ARM64) so unused dumb-buffer backend slots
answer to DRM driver names 'msm' (Adreno X2) and 'simpledrm' (UEFI framebuffer fallback).

Leaves 'virtio_gpu' intact for QEMU ARM64 testing. Strictly SHA-256 pinned to
Cuttlefish build 16373615's libminigbm_gralloc.so.
"""
import hashlib, sys
from pathlib import Path

ORIG_SHA = '15285e460212d11cf08d56fe74ae64bbb649cfea48ef76738a4639d2282f522c'
KOMEDA_OFF = 0x4dc7     # .rodata b'komeda\0'
SUN4I_OFF = 0x4f5f      # .rodata b'sun4i-drm\0'

def main():
    if len(sys.argv) != 3:
        sys.exit(f'Usage: {sys.argv[0]} SRC_SO DST_SO')
    src, dst = Path(sys.argv[1]), Path(sys.argv[2])
    data = bytearray(src.read_bytes())
    got = hashlib.sha256(data).hexdigest()
    if got != ORIG_SHA:
        sys.exit(f'unexpected libminigbm_gralloc.so sha256: {got} (expected {ORIG_SHA})')

    assert data[KOMEDA_OFF - 1] == 0 and data[KOMEDA_OFF:KOMEDA_OFF + 7] == b'komeda\x00'
    assert data[SUN4I_OFF - 1] == 0 and data[SUN4I_OFF:SUN4I_OFF + 10] == b'sun4i-drm\x00'
    assert b'\x00msm\x00' not in data, 'msm already present'
    assert b'\x00simpledrm\x00' not in data, 'simpledrm already present'

    data[KOMEDA_OFF:KOMEDA_OFF + 7] = b'msm\x00\x00\x00\x00'
    data[SUN4I_OFF:SUN4I_OFF + 10] = b'simpledrm\x00'

    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(data)
    print(f'Patched {dst} (sha256={hashlib.sha256(data).hexdigest()})')
    print('  0x4dc7: komeda    -> msm (Adreno X2 dumb/linear DMA-BUF backend)')
    print('  0x4f5f: sun4i-drm -> simpledrm (UEFI framebuffer fallback)')
    print('  virtio_gpu unchanged')

if __name__ == '__main__':
    main()
