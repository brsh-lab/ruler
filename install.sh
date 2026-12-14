#!/bin/bash
# Install locally in a persistent checkout. Never modify system Python or require sudo.
set -euo pipefail
cd "$(dirname "$0")"
launch=1
check=0
for arg in "$@"; do
    case "$arg" in
        --check) check=1 ;;
        --no-open) launch=0 ;;
        --help) echo "Usage: ./install.sh [--check] [--no-open]"; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done
fail() { echo "Ruler: $*" >&2; exit 1; }
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || fail "Use a native Apple Silicon macOS shell."
xcode-select -p >/dev/null && xcrun --find swiftc >/dev/null && xcrun --find clang++ >/dev/null || fail "Run xcode-select --install first."
python="${RULER_PYTHON:-$(command -v python3.14 || true)}"
[[ -x "$python" ]] && "$python" -c 'import sys,platform; sys.exit(not (sys.version_info[:2]==(3,14) and platform.machine()=="arm64"))' || fail "Set RULER_PYTHON to a native Python 3.14 executable."
echo "Build tools and Python ready: $python"
blender="${QUADLOOM_BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}"
if [[ -x "$blender" ]]; then echo "Blender found: $blender"; else echo "Optional: install Blender for QuadriFlow."; fi
slicer=/Applications/Slicer.app/Contents
if [[ -x "$slicer/bin/python-real" ]] && modules=$(find "$slicer/lib" -maxdepth 1 -name 'Slicer-*' -type d -print -quit) &&
    PYTHONNOUSERSITE=1 PYTHONHOME="$slicer/lib/Python" PYTHONPATH="$slicer/bin/Python:$modules" "$slicer/bin/python-real" -B tools/dicom_segment.py probe accurate; then
    echo "Segmentation dependencies found. Model weights are checked on first use."
else
    echo "Optional: install 3D Slicer and its TotalSegmentator extension for segmentation."
fi
missing=0
environment() {
    local dir="$1" package="$2" verify="$3"
    if [[ -x "$dir/bin/python3" ]] && "$dir/bin/python3" -B -c "$verify" 2>/dev/null; then
        echo "$package ready"
        return
    fi
    if ((check)); then echo "Needs setup: $package"; missing=1; return; fi
    if [[ ! -e "$dir" ]]; then "$python" -m venv "$dir"; fi
    [[ -f "$dir/pyvenv.cfg" && -x "$dir/bin/python3" ]] || fail "Invalid virtual environment: $dir"
    "$dir/bin/python3" -c 'import sys,platform; assert sys.prefix != sys.base_prefix and sys.version_info[:2]==(3,14) and platform.machine()=="arm64"' || fail "Incompatible environment: $dir"
    "$dir/bin/python3" -m pip install --only-binary=:all: "$package"
    "$dir/bin/python3" -B -c "$verify"
}
environment build/dicom-venv SimpleITK==2.5.7 'import SimpleITK as s; assert s.Version_VersionString()=="2.5.7"'
environment build/cad-runtime cadquery-ocp-novtk==8.0.1.1.0 'import OCP,importlib.metadata as m; assert m.version("cadquery-ocp-novtk")=="8.0.1.1.0"'
if ((check)); then exit "$missing"; fi
export RULER_DICOM_PYTHON="$PWD/build/dicom-venv/bin/python3"
unset RULER_DICOM_SITE
out="$PWD/build/installed"
./gui/build.sh "$out"
app="$out/BRSH Ruler.app"
# File providers can attach FinderInfo after the verified staging build is moved.
# Verify a metadata-free local copy without modifying or re-signing its contents.
if ! codesign --verify --deep --strict "$app" 2>/dev/null; then
    parent="${RULER_LOCAL_APPS:-$HOME/Applications}"
    mkdir -p "$parent"
    local_dir="$(mktemp -d "$parent/BRSH-Ruler.XXXXXX")"
    echo "Checking a clean local copy in $local_dir"
    ditto --norsrc --noextattr "$app" "$local_dir/BRSH Ruler.app"
    app="$local_dir/BRSH Ruler.app"
    codesign --verify --deep --strict "$app"
fi
"$app/Contents/Resources/dicom-runtime/dicom-python" -c 'import SimpleITK as s; print("Packaged SimpleITK", s.Version_VersionString())'
echo "Installed: $app"
if ((launch)); then open "$app"; fi
