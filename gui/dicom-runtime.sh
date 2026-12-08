#!/bin/bash
set -euo pipefail

destination="$1"
python="${RULER_DICOM_PYTHON:-$(command -v python3)}"
site="${RULER_DICOM_SITE:-}"
if [[ -z "$site" ]]; then
    site="$("$python" -c 'import importlib.util, pathlib; s = importlib.util.find_spec("SimpleITK"); print(pathlib.Path(s.origin).parent.parent if s else "")')"
fi
if [[ -z "$site" && -d build/dicom-site/SimpleITK ]]; then site="build/dicom-site"; fi
if [[ ! -d "$site/SimpleITK" ]]; then
    printf '%s\n' 'Install SimpleITK for the build Python or set RULER_DICOM_SITE to its site-packages directory.' >&2
    exit 1
fi

IFS=$'\t' read -r version standard library < <("$python" -c 'import pathlib, sys, sysconfig; p = pathlib.Path(sys.base_prefix); print(sysconfig.get_python_version(), sysconfig.get_path("stdlib"), p / "Python" if (p / "Python").is_file() else pathlib.Path(sysconfig.get_config_var("LIBDIR")) / sysconfig.get_config_var("LDLIBRARY"), sep="\t")')
extension="$site/SimpleITK/_SimpleITK.abi3.so"
if [[ ! -f "$extension" ]]; then
    printf '%s\n' 'The DICOM runtime requires the SimpleITK abi3 wheel for macOS.' >&2
    exit 1
fi
identity="$( { shasum -a 256 "$extension" "$library"; "$python" --version; } | shasum -a 256 | cut -d ' ' -f 1 )"
if [[ "$destination" == "--identity" ]]; then printf '%s\n' "$identity"; exit 0; fi

mkdir -p "$destination/lib/python$version/site-packages"
cp "$library" "$destination/Python"
# Copy locally without rsync's interprocess transport.
"$python" - "$standard" "$site" "$destination/lib/python$version" <<'PYTHON'
from pathlib import Path
from shutil import copytree, ignore_patterns
import sys

stdlib, site, target = map(Path, sys.argv[1:])
copytree(stdlib, target, dirs_exist_ok=True, symlinks=True,
         ignore=ignore_patterns("site-packages", "__pycache__", "test", "idlelib",
                                "tkinter", "ensurepip", "turtledemo", "config-*"))
copytree(site / "SimpleITK", target / "site-packages" / "SimpleITK", symlinks=True,
         ignore=ignore_patterns("__pycache__"))
PYTHON
for info in "$site"/[Ss]imple[Ii][Tt][Kk]-*.dist-info; do
    if [[ -d "$info" ]]; then cp -R "$info" "$destination/lib/python$version/site-packages/"; fi
done
xcrun clang -Os tools/dicom_python.c -o "$destination/dicom-python"
codesign --force --sign - "$destination/Python"

codesign --force --sign - "$destination/dicom-python"
"$destination/dicom-python" -c 'import SimpleITK; print("DICOM reader", SimpleITK.Version_VersionString())' >&2
