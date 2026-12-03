#!/usr/bin/env python3
"""
Injects LC_LOAD_DYLIB (or LC_LOAD_WEAK_DYLIB) into a 64-bit Mach-O executable.
Safe: verifies free Mach-O header padding before writing and skips if already present.
"""
import struct
import sys
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0x0C
LC_LOAD_WEAK_DYLIB = 0x80000018


def align8(n: int) -> int:
    return (n + 7) & ~7


def inject_dylib(binary_path: Path, dylib_install_path: str, weak: bool = False) -> None:
    data = bytearray(binary_path.read_bytes())
    magic, cputype, cpusub, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != MH_MAGIC_64:
        raise RuntimeError(f"Unsupported Mach-O magic {hex(magic)} (expected 64-bit little-endian {hex(MH_MAGIC_64)})")

    pos = 32
    min_sec_off = len(data)
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, pos)
        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB):
            name_off = struct.unpack_from("<I", data, pos + 8)[0]
            raw_name = data[pos + name_off : pos + cmdsize].split(b"\x00", 1)[0].decode("utf-8", "ignore")
            if raw_name == dylib_install_path:
                print(f"[inject_dylib] Already injected: {dylib_install_path}")
                return
        elif cmd == LC_SEGMENT_64:
            nsects = struct.unpack_from("<I", data, pos + 64)[0]
            spos = pos + 72
            for _ in range(nsects):
                sec_off = struct.unpack_from("<I", data, spos + 48)[0]
                if 0 < sec_off < min_sec_off:
                    min_sec_off = sec_off
                spos += 80
        pos += cmdsize

    end_of_cmds = 32 + sizeofcmds
    name_bytes = dylib_install_path.encode("utf-8") + b"\x00"
    cmd_size = align8(24 + len(name_bytes))
    free_space = min_sec_off - end_of_cmds
    if free_space < cmd_size:
        raise RuntimeError(f"Not enough Mach-O header padding: need {cmd_size}, have {free_space}")

    load_cmd = LC_LOAD_WEAK_DYLIB if weak else LC_LOAD_DYLIB
    # dylib_command: cmd, cmdsize, name.offset=24, timestamp=2, current_version=0x10000, compat_version=0x10000
    cmd_bytes = struct.pack("<IIIIII", load_cmd, cmd_size, 24, 2, 0x00010000, 0x00010000) + name_bytes
    cmd_bytes += b"\x00" * (cmd_size - len(cmd_bytes))

    data[end_of_cmds : end_of_cmds + cmd_size] = cmd_bytes
    struct.pack_into("<II", data, 16, ncmds + 1, sizeofcmds + cmd_size)
    binary_path.write_bytes(data)
    print(f"[inject_dylib] Injected {dylib_install_path} (cmdsize={cmd_size}, free_left={free_space - cmd_size})")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("Usage: inject_dylib.py <macho_binary> <@executable_path/Frameworks/Tweak.dylib>", file=sys.stderr)
        sys.exit(1)
    inject_dylib(Path(sys.argv[1]), sys.argv[2])
