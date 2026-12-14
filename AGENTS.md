# BRSH Ruler installation and verification

Follow [INSTALL.md](INSTALL.md) for user-facing installation and the dependency setup below for an end-to-end source build. This repository targets Apple Silicon macOS. Run the steps in the user's own environment and report any prompts, missing permissions, or unsupported dependencies that prevent completion.

## Preferred installation

Use a persistent, native Apple Silicon checkout outside iCloud. Inspect `./install.sh --check` first. Missing Python packages are expected before setup. Once the compiler and native Python 3.14 are available, run `./install.sh` from the repository root. Use `./install.sh --no-open` for headless verification. Keep the checkout and both environments in place. Report the printed app path and any missing optional components separately. Never reset local changes or replace an unrelated checkout.

Run `bash tests/run-ct-plan.sh` for coordinate and project checks. For optional segmentation, follow INSTALL.md. A module probe alone does not demonstrate successful prediction. Use only synthetic fixtures. The manual setup below is a fallback if the installer fails. When checking an installer build, substitute `build/installed` for `build/release`.

## Prepare the Mac

1. Check `uname -m`, `sw_vers`, `xcode-select -p`, `xcrun swiftc --version` and `/usr/bin/python3 --version`. For an absent compiler, start the official `xcode-select --install` flow and wait for it to finish. Use the installed SDK to compile the SwiftUI app and C++17 core.
2. Check `/Applications/Blender.app/Contents/MacOS/Blender --version`. If Blender is missing, use the official Apple Silicon build linked in [INSTALL.md](INSTALL.md). Leave an existing Blender installation in place. The normal executable path is `/Applications/Blender.app/Contents/MacOS/Blender`. For custom paths, set `QUADLOOM_BLENDER` on the process that launches the built executable. Blender 5.3 was used in the project smoke test.
3. Use a native Python 3.14 interpreter with a shared library. Set `RULER_PYTHON` to its absolute path for the commands below. The known source-build combination is Python 3.14, SimpleITK 2.5.7 and the OCP wheel shown below. Work in the repository root.

## Build and configure

```sh
"$RULER_PYTHON" -m venv build/dicom-venv
build/dicom-venv/bin/python -m pip install --only-binary=:all: SimpleITK==2.5.7
export RULER_DICOM_PYTHON="$PWD/build/dicom-venv/bin/python"

"$RULER_PYTHON" -m venv build/cad-runtime
build/cad-runtime/bin/python -m pip install --only-binary=:all: 'cadquery-ocp-novtk==8.0.1.1.0'
build/cad-runtime/bin/python -c 'import OCP; print(OCP.__version__)'

./gui/build.sh "$PWD/build/release"
codesign --verify --deep --strict "$PWD/build/release/BRSH Ruler.app"
open "$PWD/build/release/BRSH Ruler.app"
```

The build finds OCP automatically at `build/cad-runtime/bin/python3`. Keep that environment at its original path or select the interpreter through **Choose Python…** in Ruler. Configure `QUADLOOM_OCCT_PYTHON` separately if you want conversion to use the same interpreter for independent verification. For a CLI launch with this variable or `QUADLOOM_BLENDER`, invoke the app's executable directly from the shell that defines the variables.

Blender is used for selected conversion paths. Section measurements, drafting, and DICOM viewing have their own code paths. The DICOM runtime is prepared at build time. STEP import and the CAD workspace use OCP.

## Verify the install

Run this check on a synthetic, closed STL. `mktemp` gives the converter a fresh output directory on every run.

```sh
RULER_BLENDER="${QUADLOOM_BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}"
RULER_SMOKE="$(mktemp -d)"
"$RULER_BLENDER" -b --factory-startup -t 2 --python-exit-code 1 \
  --python-expr 'import bpy, sys; bpy.ops.wm.read_factory_settings(use_empty=True); bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=32, radius=25); bpy.ops.wm.stl_export(filepath=sys.argv[-1])' \
  -- "$RULER_SMOKE/sphere.stl"
QUADLOOM_BLENDER="$RULER_BLENDER" QUADLOOM_MAX_THREADS=4 \
  QUADLOOM_OCCT_PYTHON="$PWD/build/cad-runtime/bin/python3" \
  /usr/bin/python3 -B tools/convert.py "$RULER_SMOKE/sphere.stl" "$RULER_SMOKE/result" --mode fitted
/usr/bin/python3 - "$RULER_SMOKE/result" <<'PY'
import json
from pathlib import Path
import sys
result = Path(sys.argv[1])
report = json.loads((result / "conversion.json").read_text())
assert report["mode"] == "fitted", report
assert report["cad_import_verified"] is True, report
assert (result / "surface.step").stat().st_size > 0
print("PASS: fitted STEP created and verified in Open Cascade")
PY
```

When GUI access is available, check that Ruler opens, imports the synthetic STL, and opens an independent STEP model in Measure. Report GUI steps separately from the CLI smoke test. Never use personal or patient files as test inputs. If an installer needs user interaction or a check fails, report what succeeded and what the user needs to finish.
