#!/usr/bin/env python3
"""Pure-Python Android sparse image writer and checker.

Usage:
  img2simg.py RAW OUTPUT          Write an Android sparse image from RAW.
  img2simg.py --check SPARSE [RAW]
  img2simg.py --check-xz SPARSE.xz [RAW]

The writer uses 4 KiB blocks and RAW/DONT_CARE chunks. It needs no external
img2simg/simg2img tools, so fast GSI builds can create valid sparse images on
hosts without android-sdk-libsparse-utils.
"""
from __future__ import annotations

import lzma
import os
import struct
import sys

MAGIC = 0xED26FF3A
MAGIC_BYTES = b"\x3a\xff\x26\xed"
BLOCK = 4096
FILE_HDR_FMT = "<IHHHHIIII"
FILE_HDR_SIZE = struct.calcsize(FILE_HDR_FMT)  # 28
CHUNK_HDR_FMT = "<HHII"
CHUNK_HDR_SIZE = struct.calcsize(CHUNK_HDR_FMT)  # 12
CHUNK_RAW = 0xCAC1
CHUNK_FILL = 0xCAC2
CHUNK_DONT_CARE = 0xCAC3
CHUNK_CRC32 = 0xCAC4
MAX_RAW_BLOCKS = 1024
MAX_SKIP_BLOCKS = 1 << 20
ZERO = b"\x00" * BLOCK


def die(message: str) -> None:
    raise SystemExit(f"img2simg: {message}")


def write_header(out, total_blocks: int, total_chunks: int) -> None:
    out.write(
        struct.pack(
            FILE_HDR_FMT,
            MAGIC,
            1,
            0,
            FILE_HDR_SIZE,
            CHUNK_HDR_SIZE,
            BLOCK,
            total_blocks,
            total_chunks,
            0,
        )
    )


def write_chunk_header(out, chunk_type: int, blocks: int, total_size: int) -> None:
    out.write(struct.pack(CHUNK_HDR_FMT, chunk_type, 0, blocks, total_size))


def iter_chunks(raw_path: str):
    """Yield (kind, block_count, raw_bytes_or_None) chunks for RAW data."""
    pending_zero = 0
    pending_raw = bytearray()
    pending_raw_blocks = 0

    with open(raw_path, "rb") as src:
        while True:
            block = src.read(BLOCK)
            if not block:
                break
            if len(block) != BLOCK:
                die("raw image size is not a multiple of the block size")
            if block == ZERO:
                if pending_raw_blocks:
                    yield (CHUNK_RAW, pending_raw_blocks, bytes(pending_raw))
                    pending_raw = bytearray()
                    pending_raw_blocks = 0
                pending_zero += 1
            else:
                if pending_zero:
                    yield (CHUNK_DONT_CARE, pending_zero, None)
                    pending_zero = 0
                pending_raw.extend(block)
                pending_raw_blocks += 1
                if pending_raw_blocks >= MAX_RAW_BLOCKS:
                    yield (CHUNK_RAW, pending_raw_blocks, bytes(pending_raw))
                    pending_raw = bytearray()
                    pending_raw_blocks = 0
    if pending_raw_blocks:
        yield (CHUNK_RAW, pending_raw_blocks, bytes(pending_raw))
    if pending_zero:
        yield (CHUNK_DONT_CARE, pending_zero, None)


def split_skip_blocks(blocks: int):
    while blocks:
        count = min(blocks, MAX_SKIP_BLOCKS)
        yield count
        blocks -= count


def convert(raw_path: str, out) -> None:
    size = os.path.getsize(raw_path)
    if size <= 0 or size % BLOCK != 0:
        die(f"raw image size must be a positive multiple of {BLOCK}: {size}")
    total_blocks = size // BLOCK
    # First pass counts chunks; second pass streams data. This works for both
    # seekable files and non-seekable stdout pipes (for xz streaming).
    total_chunks = 0
    for kind, blocks, _data in iter_chunks(raw_path):
        total_chunks += len(list(split_skip_blocks(blocks))) if kind == CHUNK_DONT_CARE else 1
    write_header(out, total_blocks, total_chunks)
    chunks = 0
    for kind, blocks, data in iter_chunks(raw_path):
        if kind == CHUNK_RAW:
            write_chunk_header(out, CHUNK_RAW, blocks, CHUNK_HDR_SIZE + len(data))
            out.write(data)
            chunks += 1
        else:
            for count in split_skip_blocks(blocks):
                write_chunk_header(out, CHUNK_DONT_CARE, count, CHUNK_HDR_SIZE)
                chunks += 1
    if chunks != total_chunks:
        die("internal chunk count mismatch")
    out.flush()


class Reader:
    def __init__(self, stream):
        self.stream = stream

    def exact(self, count: int) -> bytes:
        data = self.stream.read(count)
        if len(data) != count:
            die("unexpected end of sparse image")
        return data


def check_stream(stream, expected_raw_size: int | None = None) -> tuple[int, int, int]:
    reader = Reader(stream)
    header = reader.exact(FILE_HDR_SIZE)
    if header[:4] != MAGIC_BYTES:
        die(f"bad sparse magic: {header[:4].hex()}")
    magic, major, minor, file_hdr_sz, chunk_hdr_sz, blk_sz, total_blks, total_chunks, _ = (
        struct.unpack(FILE_HDR_FMT, header)
    )
    if magic != MAGIC:
        die("invalid sparse magic value")
    if file_hdr_sz != FILE_HDR_SIZE or chunk_hdr_sz != CHUNK_HDR_SIZE:
        die("unsupported sparse header sizes")
    if major != 1 or blk_sz != BLOCK:
        die(f"unsupported sparse format: version {major}.{minor}, block {blk_sz}")

    seen_blocks = 0
    for index in range(total_chunks):
        chunk = reader.exact(CHUNK_HDR_SIZE)
        chunk_type, _reserved, chunk_sz, total_sz = struct.unpack(CHUNK_HDR_FMT, chunk)
        if chunk_type == CHUNK_RAW:
            want = CHUNK_HDR_SIZE + chunk_sz * blk_sz
            if total_sz != want:
                die(f"RAW chunk {index} size mismatch")
            left = chunk_sz * blk_sz
            while left:
                step = min(left, 1 << 20)
                reader.exact(step)
                left -= step
        elif chunk_type == CHUNK_FILL:
            if total_sz != CHUNK_HDR_SIZE + 4:
                die(f"FILL chunk {index} size mismatch")
            reader.exact(4)
        elif chunk_type == CHUNK_DONT_CARE:
            if total_sz != CHUNK_HDR_SIZE:
                die(f"DONT_CARE chunk {index} size mismatch")
        elif chunk_type == CHUNK_CRC32:
            if total_sz != CHUNK_HDR_SIZE + 4:
                die(f"CRC32 chunk {index} size mismatch")
            reader.exact(4)
        else:
            die(f"unknown chunk type 0x{chunk_type:04x} at chunk {index}")
        seen_blocks += chunk_sz
        if seen_blocks > total_blks:
            die("chunk blocks exceed total_blocks")

    if seen_blocks != total_blks:
        die(f"chunk block count {seen_blocks} != total_blocks {total_blks}")
    if stream.read(1):
        die("trailing data after sparse image")
    raw_size = total_blks * blk_sz
    if expected_raw_size is not None and raw_size != expected_raw_size:
        die(f"sparse raw size {raw_size} != expected {expected_raw_size}")
    print(
        "sparse check: PASS (magic 3a ff 26 ed, format 1.0, "
        f"block {blk_sz}, blocks {total_blks}, chunks {total_chunks}, raw bytes {raw_size})"
    )
    return blk_sz, total_blks, total_chunks


def check_file(path: str, expected: int | None) -> None:
    if path == "-":
        check_stream(sys.stdin.buffer, expected)
        return
    with open(path, "rb") as fh:
        check_stream(fh, expected)


def check_xz(path: str, expected: int | None) -> None:
    with lzma.open(path, "rb") as fh:
        check_stream(fh, expected)


def main(argv: list[str]) -> int:
    args = list(argv[1:])
    if not args or args[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0 if args else 2
    mode = "write"
    if args[0] == "--check":
        mode = "check"
        args = args[1:]
        if not (1 <= len(args) <= 2):
            die("--check needs SPARSE [RAW]")
        expected = os.path.getsize(args[1]) if len(args) == 2 else None
        check_file(args[0], expected)
        return 0
    if args[0] == "--check-xz":
        args = args[1:]
        if not (1 <= len(args) <= 2):
            die("--check-xz needs SPARSE.xz [RAW]")
        expected = os.path.getsize(args[1]) if len(args) == 2 else None
        check_xz(args[0], expected)
        return 0
    if len(args) != 2:
        die("usage: img2simg.py RAW OUTPUT | --check SPARSE [RAW] | --check-xz SPARSE.xz [RAW]")
    raw_path, out_path = args
    if out_path == "-":
        convert(raw_path, sys.stdout.buffer)
        return 0
    with open(out_path, "wb") as out:
        convert(raw_path, out)
    if os.path.getsize(out_path) < FILE_HDR_SIZE:
        die("sparse output is too small")
    with open(out_path, "rb") as fh:
        check_stream(fh, os.path.getsize(raw_path))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
