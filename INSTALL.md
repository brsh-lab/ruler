# Install BRSH Ruler on macOS

This guide covers Apple Silicon Macs. BRSH Ruler uses Blender's built-in QuadriFlow to reconstruct quad meshes for the **mtbo** smooth STL-to-STEP workflow. Blender runs in the background. You do not need to install a Blender add-on.

## Install with an AI agent

Copy this request into an agent that can run commands on your Mac:

> Установи BRSH Ruler из https://github.com/brsh-lab/ruler на мой Mac. Прочитай AGENTS.md и INSTALL.md. Используй постоянную папку, запусти ./install.sh, проверь сборку и открой приложение. Отдельно сообщи, готовы ли Blender и сегментация через 3D Slicer. Для проверок используй только синтетические данные.

### One-command source installation

Use a persistent folder outside cloud-synced directories. The application references the CAD environment inside this checkout. Keep it in place.

```sh
git clone https://github.com/brsh-lab/ruler.git "$HOME/BRSH-Ruler"
cd "$HOME/BRSH-Ruler" && ./install.sh
```

For an existing checkout, review local changes and use `git pull --ff-only` on main before rerunning the installer. Never discard local edits. Quit Ruler before updating. The installer builds `build/installed/BRSH Ruler.app`, verifies the signature, tests the packaged DICOM runtime and opens the app. If file-provider metadata interferes with verification, the installer makes a clean copy in a new folder under `~/Applications` and verifies the original signature there. Use the final printed path. Use `--no-open` for unattended builds. Use `--check` for diagnostics only. An exit status of 1 means a required tool or Python package needs setup. A fresh checkout normally needs both packages.

Prerequisites are an Apple Silicon Mac, Apple Command Line Tools or Xcode, and a native [Python 3.14](https://www.python.org/downloads/macos/) with a shared library. Set `RULER_PYTHON` to its absolute executable path if needed. The installer downloads pinned Python packages from the configured pip index into project environments. No sudo is needed.

### Optional segmentation

Install [3D Slicer](https://www.slicer.org/) as `/Applications/Slicer.app`, install TotalSegmentator through its extension manager, restart Slicer and complete its dependency setup. Run `./install.sh --check` again. The probe checks module availability only. The first segmentation may download model weights. A successful build alone does not verify inference. Blender is needed separately for QuadriFlow.

[AGENTS.md](AGENTS.md) documents exact runtime setup and a reproducible end-to-end test. It uses a synthetic sphere, so the agent does not need any personal data or models.

## Use the release app

1. Download the Apple Silicon archive from this repository's **Releases** page, if a build has been published. Unzip it and move **BRSH Ruler.app** to **Applications**.
2. Download the macOS Apple Silicon build from the [official Blender download page](https://www.blender.org/download/). Open the DMG and drag **Blender.app** to **Applications**. Keep the name **Blender.app** so Ruler can find it.
3. Run this check in Terminal. It prints the installed Blender version.

   ```sh
   /Applications/Blender.app/Contents/MacOS/Blender --version
   ```

4. Install Apple's [Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/) if this Mac does not already have Xcode or the tools. The converter uses the system Python provided by those tools.

   ```sh
   xcode-select --install
   /usr/bin/python3 --version
   ```

   Wait for installation to finish before checking Python. If macOS blocks a downloaded Ruler build, verify that it came from this repository's release and follow the release's signing instructions. The local source build below is also available.

## Build from source

Clone this repository using **Code → HTTPS**, or download and unpack its source archive. Open Terminal in the repository root. Install the Command Line Tools as above and install a native Apple Silicon [Python 3.14](https://www.python.org/downloads/macos/) if needed. The build packages the SimpleITK DICOM runtime from a macOS `abi3` wheel.

```sh
python3.14 -m venv build/dicom-venv
build/dicom-venv/bin/python -m pip install --only-binary=:all: SimpleITK==2.5.7
export RULER_DICOM_PYTHON="$PWD/build/dicom-venv/bin/python"
./gui/launch.sh
```

To build without opening a window, run `./gui/build.sh "$PWD/build/release"` in the same shell. The app is then in `build/release/BRSH Ruler.app`. For VS Code, open `Quadloom.code-workspace` and use **Launch BRSH Ruler** once its terminal environment can locate the SimpleITK wheel. The Terminal commands above set that location explicitly.

## Check smooth conversion

1. Open **Converter**, import one clean, closed STL of a rounded object and select its body. Use an STL exported in millimetres.
2. Choose **mtbo** and click **Convert to STEP**. The build should load the quad-result preview after the QuadriFlow and STEP checks pass.
3. Compare the source and result, then use **File → Export STEP**. If the smooth result fails a geometry check, review the conversion log. Try a simple closed test model to distinguish an installation issue from a model-specific failure.

| Symptom | What to check |
| --- | --- |
| Ruler reports that Blender is missing | Check the full Blender executable path above. If you have renamed or relocated Blender, an advanced source launch can set `QUADLOOM_BLENDER` to the full executable path. |
| Source build reports missing SimpleITK or an incompatible wheel | Confirm that `RULER_DICOM_PYTHON` points to the environment where pip installed the native macOS wheel. |
| STEP import or CAD asks for a Python runtime | These features use Open Cascade through a separate Python environment. Follow [CAD setup](README.md#рабочее-пространство-cad) and select the environment's Python in **Choose Python…**. |
| OCCT verification is unavailable | Install OCP in its own Python environment. The converter can use it for independent verification via `QUADLOOM_OCCT_PYTHON`. |

For a custom Blender path, start the built executable from Terminal so that the GUI inherits the override:

```sh
QUADLOOM_BLENDER="/path/to/Blender.app/Contents/MacOS/Blender" \
  "$PWD/build/release/BRSH Ruler.app/Contents/MacOS/BRSH Ruler"
```

See the [macOS user guide](gui/README.md) for workspace controls and conversion modes.
