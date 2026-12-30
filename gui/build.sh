#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "$0")/.." && pwd)"
workspace_id="$(printf '%s' "$project" | shasum -a 256 | cut -c1-16)"
user_temp="$(getconf DARWIN_USER_TEMP_DIR)"
output="${1:-${user_temp%/}/quadloom-app-$workspace_id}"
mkdir -p "$output"
output="$(cd -- "$output" && pwd)"
app_name="BRSH Ruler.app"
app="$output/$app_name"
cd "$project"
make -j2 all >&2

binaries=(ou-patch-step ou-profile ou-global ou-bounds ou-check ou-nurbs ou-nurbs-verify ou-nurbs-fit ou-deviation)
scripts=(profile_solid.py socket_quad.py convert.py verify_global.py check_remesh.py check_step.py check_occt.py quadriflow_cage.py planar_step.py stl_seams.py internal_sheet.py check_internal_sheet.py assemble_step.py cad_workspace.py dicom_volume.py dicom_segment.py)
sources=(gui/App.swift gui/QuadPreview.swift gui/OrientationCube.swift gui/SelectionContour.swift gui/Project.swift gui/Deviation.swift gui/Presentation.swift gui/Measurements.swift gui/MeasureView.swift gui/Branding.swift gui/InterfaceLanguage.swift gui/Drafting.swift gui/DraftingView.swift gui/DraftingCanvas.swift gui/DraftingEdges.swift gui/BodyColor.swift gui/Settings.swift gui/SectionPreview.swift gui/MeasureConstruction.swift gui/MeasureCommands.swift gui/CADWorkspace.swift gui/CADInteraction.swift gui/CADConstruction.swift gui/CADCutGuide.swift gui/CADView.swift gui/DICOMView.swift gui/DICOMPlanning.swift gui/DICOMSegmentation.swift gui/SegmentationPicker.swift gui/DICOMSliceView.swift gui/DICOMVolume.swift gui/ScrewTrajectoryEditor.swift)
fonts=(gui/Fonts/*.ttf gui/Fonts/*-OFL.txt)
localization=gui/ru.lproj/Localizable.strings
cad_python=""
if [[ -x "$project/build/cad-runtime/bin/python3" ]]; then
    cad_python="$project/build/cad-runtime/bin/python3"
fi
dicom_identity="$(./gui/dicom-runtime.sh --identity)"
fingerprint="$(
    { printf '%s\n' "$cad_python" "$dicom_identity"; shasum -a 256 examples/Guide-demo.step gui/build.sh gui/dicom-runtime.sh tools/dicom_python.c gui/Info.plist gui/Ruler.icns gui/Ruler.png "$localization" "${sources[@]}" "${fonts[@]}" \
        "${binaries[@]/#/build/}" "${scripts[@]/#/tools/}" ; } | shasum -a 256 | cut -d ' ' -f 1
)"
marker="$app/Contents/Resources/build-fingerprint"
if [[ -x "$app/Contents/MacOS/BRSH Ruler" && -f "$marker" && "$(cat "$marker")" == "$fingerprint" ]]; then
    printf '%s\n' "$app"
    exit 0
fi

staging="$(mktemp -d "${TMPDIR:-/tmp}/quadloom-build.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/$app_name/Contents"
runtime="$bundle/Resources/engine"
mkdir -p "$bundle/MacOS" "$bundle/Resources/Fonts" "$runtime/build" "$runtime/tools"
if [[ -n "$cad_python" ]]; then
    printf '%s\n' "$cad_python" > "$runtime/cad-python-path"
fi
cp "$project/gui/Info.plist" "$bundle/Info.plist"
cp examples/Guide-demo.step gui/Ruler.icns gui/Ruler.png "$bundle/Resources/"
cp "${fonts[@]}" "$bundle/Resources/Fonts/"
mkdir -p "$bundle/Resources/ru.lproj"
cp "$localization" "$bundle/Resources/ru.lproj/"
for binary in "${binaries[@]}"; do
    cp "$project/build/$binary" "$runtime/build/"
done
for script in "${scripts[@]}"; do
    cp "$project/tools/$script" "$runtime/tools/"
done

./gui/dicom-runtime.sh "$bundle/Resources/dicom-runtime"

xcrun swiftc -module-cache-path "$project/build/swift-modules" -O -swift-version 5 -parse-as-library \
    "${sources[@]}" \
    -o "$bundle/MacOS/BRSH Ruler"
printf '%s\n' "$fingerprint" > "$bundle/Resources/build-fingerprint"
xattr -cr "$staging/$app_name"
codesign --force --sign - "$staging/$app_name"
codesign --verify --deep --strict "$staging/$app_name"
if [[ -e "$app" ]]; then
    mv "$app" "$staging/previous.app"
fi
if ! mv "$staging/$app_name" "$app"; then
    if [[ -e "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$app"
    fi
    exit 1
fi
printf '%s\n' "$app"
