#!/usr/bin/env python3
"""Create an Android boot image v0 for the SM-T530/LK2ND boot path."""
from __future__ import annotations

import argparse
import hashlib
import struct
from pathlib import Path


def align(data: bytes, page_size: int) -> bytes:
    return data + b"\0" * ((-len(data)) % page_size)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--kernel", required=True)
    parser.add_argument("--ramdisk", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--cmdline", required=True)
    parser.add_argument("--page-size", type=int, default=2048)
    parser.add_argument("--base", type=lambda value: int(value, 0), default=0)
    parser.add_argument("--kernel-offset", type=lambda value: int(value, 0), default=0x8000)
    parser.add_argument("--ramdisk-offset", type=lambda value: int(value, 0), default=0x02000000)
    parser.add_argument("--second-offset", type=lambda value: int(value, 0), default=0x00F00000)
    parser.add_argument("--tags-offset", type=lambda value: int(value, 0), default=0x01E00000)
    parser.add_argument("--name", default="matissewifi")
    args = parser.parse_args()

    kernel = Path(args.kernel).read_bytes()
    ramdisk = Path(args.ramdisk).read_bytes()
    name = args.name.encode("ascii", "strict")[:16].ljust(16, b"\0")
    raw_cmdline = args.cmdline.encode("ascii", "strict")
    if len(raw_cmdline) > 512:
        raise SystemExit("Kernel command line exceeds the Android boot header v0 limit of 512 bytes")
    cmdline = raw_cmdline.ljust(512, b"\0")

    page = args.page_size
    if page < 2048 or page & (page - 1):
        raise SystemExit("Page size must be a power of two and at least 2048")

    # Android boot image v0 header: 1632 bytes.
    digest = hashlib.sha1()
    digest.update(kernel)
    digest.update(struct.pack("<I", len(kernel)))
    digest.update(ramdisk)
    digest.update(struct.pack("<I", len(ramdisk)))
    digest.update(struct.pack("<I", 0))  # empty second stage
    digest_words = struct.unpack("<5I", digest.digest()) + (0, 0, 0)

    header = struct.pack(
        "<8s10I16s512s8I1024s",
        b"ANDROID!",
        len(kernel), args.base + args.kernel_offset,
        len(ramdisk), args.base + args.ramdisk_offset,
        0, args.base + args.second_offset,
        args.base + args.tags_offset,
        page, 0, 0,
        name, cmdline,
        *digest_words,
        b"\0" * 1024,
    )
    if len(header) > page:
        raise SystemExit("Boot header does not fit in the selected page size")

    image = bytearray(header)
    image.extend(b"\0" * (page - len(header)))
    image.extend(align(kernel, page))
    image.extend(align(ramdisk, page))
    Path(args.output).write_bytes(image)
    print(
        f"Wrote {args.output}: {len(image):,} bytes; "
        f"kernel={len(kernel):,}; ramdisk={len(ramdisk):,}; page={page}"
    )


if __name__ == "__main__":
    main()
