"""Validate an extracted Blender payload, not the installer wrapper."""
import argparse
import json
from pathlib import Path
import struct

ARM64 = 0xAA64
NATIVE_SUFFIXES = {".exe", ".dll", ".pyd", ".ocx", ".sys", ".cpl", ".scr"}


def read_machine(path):
    with path.open("rb") as f:
        header = f.read(64)
        if not header.startswith(b"MZ"):
            return None
        if len(header) < 64:
            raise ValueError("incomplete DOS header")
        offset = struct.unpack_from("<I", header, 0x3C)[0]
        if offset < 64 or offset > path.stat().st_size - 24:
            raise ValueError("invalid PE header offset")
        f.seek(offset)
        pe = f.read(24)
        if pe[:4] != b"PE\0\0":
            raise ValueError("missing PE signature")
        return struct.unpack_from("<H", pe, 4)[0]


def verify(root):
    entries, errors = [], []
    names = set()
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
        if path.is_symlink() or (hasattr(path, "is_junction") and path.is_junction()):
            errors.append(f"{rel}: symbolic link/junction not supported in payload")
            continue
        if not path.is_file():
            continue
        try:
            machine = read_machine(path)
            if machine is None:
                if path.suffix.lower() in NATIVE_SUFFIXES:
                    errors.append(f"{rel}: not a PE image")
                continue
            names.add(path.name.lower())
            entries.append({"path": rel, "machine": f"0x{machine:04x}"})
            if machine != ARM64:
                errors.append(f"{rel}: wrong PE machine 0x{machine:04x}, expected 0xaa64")
        except (OSError, ValueError) as e:
            errors.append(f"{rel}: {e}")
    for name in ("blender.exe", "python310.dll"):
        if name not in names:
            errors.append(f"required payload file missing: {name}")
    return {"files": entries, "errors": errors}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("payload", type=Path, help="directory from a clean installer extraction")
    args = ap.parse_args()
    if not args.payload.is_dir():
        ap.error("payload must be an existing directory")
    report = verify(args.payload)
    print(json.dumps(report, ensure_ascii=True, indent=2))
    return int(bool(report["errors"]))


if __name__ == "__main__":
    raise SystemExit(main())
