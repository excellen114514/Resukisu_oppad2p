#!/usr/bin/env python3
"""
Verify KMI / MODVERSIONS CRC compatibility of a built vmlinux.symvers against
Xiaomi Redmi Pad SE (xun / SM6225) Evolution X (android13-8) vendor modules.

Modes:
  1. Generate baseline TSV + module export list from a directory of stock .ko files:
       verify_kmi_crc.py --dump <modules_dir> <out_crc_tsv> <out_exports_txt>

  2. Verify a built vmlinux.symvers against the baseline TSV + module exports:
       verify_kmi_crc.py --check <vmlinux.symvers> <crc_tsv> [exports_txt]
"""

import argparse
import os
import struct
import subprocess
import sys
from pathlib import Path


def parse_ko_versions(ko_path: Path) -> dict[str, int]:
    """Extract (symbol_name -> crc) entries from ELF __versions section."""
    out = subprocess.check_output(
        ["readelf", "-SW", str(ko_path)],
        text=True,
        stderr=subprocess.DEVNULL,
    )
    off = sz = None
    for line in out.splitlines():
        if " __versions " in line:
            # Example: [18] __versions PROGBITS 0000000000000000 001f00 000880 ...
            after = line.split("]", 1)[1].split()
            # Name Type Address Off Size
            off = int(after[3], 16)
            sz = int(after[4], 16)
            break
    if off is None or sz is None:
        return {}

    data = ko_path.read_bytes()
    result: dict[str, int] = {}
    for pos in range(0, sz, 64):
        if off + pos + 64 > len(data):
            break
        crc = struct.unpack("<Q", data[off + pos : off + pos + 8])[0]
        raw_name = data[off + pos + 8 : off + pos + 64].split(b"\x00", 1)[0]
        name = raw_name.decode("ascii", errors="ignore").strip()
        if name:
            result[name] = crc
    return result


def parse_ko_exports(ko_path: Path) -> set[str]:
    """Extract exported symbol names (__ksymtab* / __crc_*) from a .ko file."""
    out = subprocess.check_output(
        ["readelf", "-sW", str(ko_path)],
        text=True,
        stderr=subprocess.DEVNULL,
    )
    exports: set[str] = set()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 8:
            continue
        name = parts[-1]
        if name.startswith("__crc_"):
            exports.add(name[len("__crc_") :])
    return exports


def dump_baseline(modules_dir: Path, out_crc: Path, out_exports: Path) -> int:
    kos = sorted(modules_dir.rglob("*.ko"))
    if not kos:
        print(f"ERROR: No .ko files found under {modules_dir}", file=sys.stderr)
        return 1

    imports: dict[str, int] = {}
    exports: set[str] = set()
    conflicts = 0

    for ko in kos:
        for sym, crc in parse_ko_versions(ko).items():
            if sym in imports and imports[sym] != crc:
                print(
                    f"WARN: CRC conflict in stock modules for {sym}: "
                    f"{hex(imports[sym])} vs {hex(crc)} ({ko.name})",
                    file=sys.stderr,
                )
                conflicts += 1
            imports[sym] = crc
        exports.update(parse_ko_exports(ko))

    out_crc.parent.mkdir(parents=True, exist_ok=True)
    with out_crc.open("w", encoding="utf-8") as f:
        f.write(
            "# Redmi Pad SE (xun / SM6225) Evolution X (OS1.0.3.0 / android13-8) "
            "vendor module imported (symbol, CRC) baseline\n"
        )
        f.write(f"# Modules scanned: {len(kos)}, unique imported symbols: {len(imports)}\n")
        for sym in sorted(imports):
            f.write(f"{sym}\t0x{imports[sym]:08x}\n")

    with out_exports.open("w", encoding="utf-8") as f:
        f.write(
            "# Redmi Pad SE (xun / SM6225) vendor module inter-module exported symbols\n"
        )
        f.write(f"# Modules scanned: {len(kos)}, exported symbols: {len(exports)}\n")
        for sym in sorted(exports):
            f.write(f"{sym}\n")

    print(
        f"Dumped baseline from {len(kos)} modules: "
        f"{len(imports)} imported symbols, {len(exports)} module exports "
        f"(conflicts={conflicts})"
    )
    return 0


def load_vmlinux_symvers(path: Path) -> dict[str, int]:
    symvers: dict[str, int] = {}
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                parts = line.split()
            if len(parts) < 2:
                continue
            crc = int(parts[0], 16)
            sym = parts[1]
            symvers[sym] = crc
    return symvers


def load_crc_tsv(path: Path) -> dict[str, int]:
    baseline: dict[str, int] = {}
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            sym, crc_hex = line.split("\t")[:2]
            baseline[sym] = int(crc_hex, 16)
    return baseline


def load_exports_txt(path: Path) -> set[str]:
    exports: set[str] = set()
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            exports.add(line)
    return exports


def check_symvers(
    symvers_path: Path, crc_tsv_path: Path, exports_path: Path | None
) -> int:
    ours = load_vmlinux_symvers(symvers_path)
    baseline = load_crc_tsv(crc_tsv_path)
    mod_exports = load_exports_txt(exports_path) if exports_path and exports_path.is_file() else set()

    matched = 0
    mismatched: list[tuple[str, int, int]] = []
    missing_from_vmlinux: list[str] = []
    provided_by_modules: list[str] = []

    for sym, expected_crc in baseline.items():
        if sym in ours:
            if ours[sym] == expected_crc:
                matched += 1
            else:
                mismatched.append((sym, expected_crc, ours[sym]))
        elif sym in mod_exports:
            provided_by_modules.append(sym)
        else:
            missing_from_vmlinux.append(sym)

    print(f"[vmlinux.symvers] total exported symbols : {len(ours)}")
    print(f"[baseline]        vendor imported symbols: {len(baseline)}")
    print(f"[check]           CRC matched in vmlinux : {matched}")
    print(f"[check]           provided by vendor .ko : {len(provided_by_modules)}")
    print(f"[check]           CRC mismatched         : {len(mismatched)}")
    print(f"[check]           unresolved missing     : {len(missing_from_vmlinux)}")

    if "module_layout" in ours:
        print(f"[check]           module_layout CRC      : 0x{ours['module_layout']:08x}")

    if mismatched:
        print("\nERROR: CRC mismatches detected (first 30):", file=sys.stderr)
        for sym, exp, got in mismatched[:30]:
            print(f"  {sym}: expected 0x{exp:08x}, got 0x{got:08x}", file=sys.stderr)

    if missing_from_vmlinux:
        print("\nERROR: Unresolved symbols missing from vmlinux (first 30):", file=sys.stderr)
        for sym in missing_from_vmlinux[:30]:
            print(f"  {sym}", file=sys.stderr)

    if mismatched or missing_from_vmlinux:
        return 1

    print("PASS: 100% KMI/CRC compatibility verified for xun (android13-8)!")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify xun GKI 5.15 KMI/CRC compatibility")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--dump", nargs=3, metavar=("MODULES_DIR", "OUT_CRC_TSV", "OUT_EXPORTS_TXT"))
    group.add_argument("--check", nargs="+", metavar="ARG")
    args = parser.parse_args()

    if args.dump:
        return dump_baseline(Path(args.dump[0]), Path(args.dump[1]), Path(args.dump[2]))

    if len(args.check) not in (2, 3):
        parser.error("--check requires <vmlinux.symvers> <crc_tsv> [exports_txt]")
    symvers_path = Path(args.check[0])
    crc_tsv_path = Path(args.check[1])
    exports_path = Path(args.check[2]) if len(args.check) == 3 else None
    return check_symvers(symvers_path, crc_tsv_path, exports_path)


if __name__ == "__main__":
    sys.exit(main())
