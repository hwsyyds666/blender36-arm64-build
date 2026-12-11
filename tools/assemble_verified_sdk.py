"""Stage verified Blender 3.6 ARM64 dependencies. This does not build Blender."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

from verify_arm64 import ARM64, NATIVE_SUFFIXES, read_machine


PACKAGES = {
    "image": ("zlib", "imath", "openexr"),
    "compression": ("blosc", "pthreads"),
    "foundation": ("png", "jpeg", "zstd", "brotli", "webp"),
    "geometry": ("embree", "openjpeg", "pugixml", "sndfile"),
    "text_math": ("freetype", "harfbuzz", "fribidi", "tiff", "gmp", "epoxy", "sse2neon"),
}


def require_file(path):
    if not path.is_file():
        raise FileNotFoundError(f"Required file missing: {path}")
    return path


def require_dir(path):
    if not path.is_dir():
        raise FileNotFoundError(f"Required directory missing: {path}")
    return path


def copy_tree(src, dest):
    shutil.copytree(require_dir(src), dest)


def stage(inputs, sdk, render_deps=False, osl_deps=False):
    """The caller must supply the independently verified artifact directories."""
    if sdk.exists():
        raise FileExistsError(f"Refusing to overlay an existing SDK: {sdk}")
    for family, packages in PACKAGES.items():
        for name in packages:
            require_dir(inputs / family / name)
    for name in ("tbb", "boost", "openvdb", "fftw3", "openpgl", "python", "numpy"):
        require_dir(inputs / name)

    if osl_deps and not render_deps:
        raise ValueError("OSL staging requires image and rendering dependencies")
    render = ("openimageio", "opencolorio", "openimagedenoise") if render_deps else ()
    for name in render:
        require_dir(inputs / name)
    for name in (("llvm", "clang", "osl") if osl_deps else ()):
        require_dir(inputs / name)

    sdk.mkdir(parents=True)
    for family, packages in PACKAGES.items():
        for name in packages:
            copy_tree(inputs / family / name, sdk / name)
    for name in ("tbb", "boost", "openvdb", "fftw3", "openpgl"):
        copy_tree(inputs / name, sdk / name)
    for name in render:
        copy_tree(inputs / name / name if name == "openimagedenoise" else inputs / name, sdk / name)
    if osl_deps:
        for name in ("llvm", "osl"):
            copy_tree(inputs / name, sdk / name)
        clang = inputs / "clang"
        for name in ("clang", "clang-c"):
            copy_tree(clang / "include" / name, sdk / "llvm" / "include" / name)
        libs = sorted((clang / "lib").glob("clang*.lib"))
        if len(libs) < 10:
            raise RuntimeError("Incomplete Clang frontend SDK")
        for lib in libs:
            shutil.copy2(lib, sdk / "llvm" / "lib" / lib.name)

    boost = sdk / "boost" / "include"
    (boost / "boost-1_80" / "boost").rename(boost / "boost")
    (boost / "boost-1_80").rmdir()

    py_src = inputs / "python"
    py_dir = sdk / "python" / "310"
    for src_name, dst_name in (("Lib", "lib"), ("DLLs", "DLLs"), ("include", "include"), ("libs", "libs")):
        copy_tree(py_src / src_name, py_dir / dst_name)

    py_bin = py_dir / "bin"
    py_bin.mkdir()
    for src in py_src.iterdir():
        if src.is_file() and src.suffix.lower() in {".dll", ".exe"}:
            shutil.copy2(src, py_bin / src.name)
    for rel in ("bin/python.exe", "bin/python310.dll", "bin/python3.dll", "libs/python310.lib", "include/Python.h"):
        require_file(py_dir / rel)
    require_file(sdk / "openvdb" / "python" / "pyopenvdb.pyd")
    require_file(sdk / "openvdb" / "include" / "nanovdb" / "NanoVDB.h")

    wheels = list((inputs / "numpy").glob("numpy-1.23.5-*-win_arm64.whl"))
    if len(wheels) != 1:
        raise RuntimeError(f"Expected exactly one NumPy 1.23.5 Win ARM64 wheel, got {wheels}")
    interpreter = require_file(py_src / "python.exe")
    if read_machine(interpreter) != ARM64:
        raise RuntimeError(f"Expected native CPython interpreter: {interpreter}")
    subprocess.run(
        [str(interpreter), "-m", "pip", "install", "--no-deps", "--no-index",
         "--target", str(py_dir / "lib" / "site-packages"), str(wheels[0])],
        check=True,
    )
    require_file(py_dir / "lib" / "site-packages" / "numpy" / "core" / "include" / "numpy" / "arrayobject.h")

    report = []
    for path in sorted(sdk.rglob("*")):
        if path.is_symlink() or (hasattr(path, "is_junction") and path.is_junction()):
            raise RuntimeError(f"Unexpected link in staged SDK: {path}")
        if not path.is_file():
            continue
        machine = read_machine(path)
        if machine is None:
            if path.suffix.lower() in NATIVE_SUFFIXES:
                raise RuntimeError(f"Native filename is not a PE image: {path}")
            continue
        if machine != ARM64:
            raise RuntimeError(f"Non-ARM64 PE in staged SDK: {path} (0x{machine:04x})")
        with path.open("rb") as archive:
            digest = hashlib.sha256()
            for block in iter(lambda: archive.read(1 << 20), b""):
                digest.update(block)
        report.append({"file": path.relative_to(sdk).as_posix(), "machine": "0xaa64", "sha256": digest.hexdigest()})
    (sdk / "sdk-pe-manifest.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"Staged a partial Blender 3.6 SDK containing {len(report)} verified ARM64 PE files.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path, help="root of extracted, independently verified artifacts")
    parser.add_argument("sdk", type=Path, help="new target directory (must not exist)")
    parser.add_argument("--render-deps", action="store_true")
    parser.add_argument("--osl-deps", action="store_true")
    args = parser.parse_args()
    stage(args.inputs.resolve(), args.sdk.resolve(), args.render_deps, args.osl_deps)


if __name__ == "__main__":
    main()
