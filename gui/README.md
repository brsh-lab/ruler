# BRSH Ruler for macOS

BRSH Ruler is a macOS application by BRSH lab for geometry conversion,
measurement, drafting, and CAD. The STL → STEP engine is named **mtbo**.

## Start a workspace

Choose **Converter**, **Measure**, **Drawing**, or **CAD** on the start screen.
**Manage Workspaces** controls which built-in blocks appear. Expand **Learning** and select a workspace for a short lesson. Each block has
an **Import** and **Export** menu in the top toolbar. Import one or more
binary or text STL files, STEP files, or a mix of both. STEP import uses
Open Cascade through the configured Python/OCP runtime.

Use **Export** to write STL or STEP. Exporting STEP from STL runs the conversion
inside the current block. In CAD, imported STL is shown as a reference and
**Prepare STL for CAD** builds editable solids where conversion succeeds.
STEP results are kept as STEP geometry. STL export tessellates them.

## Convert and export

On Apple Silicon, the converter uses Python from the Command Line Tools and
the C++ binaries in the app bundle. Select STL bodies and click **Convert to
STEP**. Use **Export OBJ** for a reconstructed quad mesh when available.
Parts within one STL are identified by shared triangle edges.
Click a body or drag a selection rectangle. Shift adds bodies, and a second
Shift-click removes a body from the selection. Click the name above a contour
to rename it from either viewport. Orange outlines identify the source and blue
outlines identify the result. The result view shows the number
of converted parts when the assembly is incomplete.

The **STL** and **STP** buttons open separate body lists. Hiding a body with the
eye button releases its preview memory. Showing it again reloads the preview
from disk. Hidden STEP bodies are included in exports. The lists support
hiding or deleting selected groups. Delete removes the selection in the active
viewport or list. ⌘Z restores up to three deletion actions in the current tab.
Conversion works through the selected bodies in sequence and continues when
one body fails validation.

| Mode | Use | Result |
| --- | --- | --- |
| **mtbo** | Complex forms and smooth transitions | QuadriFlow in Blender builds a quad mesh. BRSH Ruler fits NURBS surfaces and validates the 0.25 mm tolerance in both directions. |
| **Planar Faces** | Predominantly planar parts with up to 30,000 triangles | Adjacent coplanar triangles are merged where topology permits. Curved regions retain the STL facets. |

For some non-manifold STLs, mtbo checks whether an attached planar sheet
lies inside a single closed shell. If verified, the result is a faceted STEP of
the outer shell. If the shell needs simplification, validation checks deviation
in both directions and reserves part of the tolerance for the planar faces.

If the initial QuadriFlow targets fail, a regular fit that failed distance coverage
can be subdivided and projected onto the original STL, up to two times and 200,000
quads. Every refined candidate must pass the same NURBS distance, regularity,
intersection and STEP checks. Dense refinement increases time and memory use.
The interface reports failure if the smooth result still cannot pass. A faceted
fallback is available only through the explicit command-line option
`--allow-planar-fallback`; it is not enabled by the interface.

mtbo uses Blender from the Applications folder. By default Blender can
use half the logical cores. Set `QUADLOOM_MAX_THREADS` to choose a different
limit. If OCP is available, BRSH Ruler reimports the result with OCCT and checks a
Boolean subtraction. A failed OCCT check blocks export. If OCP is absent, the
status reports that independent validation is unavailable. Set
`QUADLOOM_OCCT_PYTHON` to select a Python installation with OCP.

## Projects and viewports

**File → Save Project** (⌘S) saves STL files, STEP results, body names and
visibility, mode, and camera state together. BRSH Ruler uses the same `.quadloom`
format as earlier releases. Use **Open Project** (⌘O) to reopen a project and
**Save Project As** (⇧⌘S) to create a copy. Deletion history lasts until the
tab closes.

Right-drag to orbit, middle-drag to pan, and scroll or pinch to zoom. The
bottom bar includes mesh edges, fit, and the conversion log. For NURBS results
you can switch to the quad mesh. Click a face, edge, or corner of the view cube
for a shared camera angle. Keys `1` through `6` select front, back, right,
left, top, and bottom.

**Deviation** colors the STEP preview using its distance to the nearest point
on the original STL. The same 0 to 0.25 mm scale applies to each body. Hover
to see an interpolated distance. The map shows local deviation in one
direction. Conversion tolerance is validated separately in both directions.

## Construction and measurement

Open **Measure** from the top bar. Use **Plane on Surface** in the bottom dock
and click an STL or STEP preview to align a square to the surface at that point.
Use the orientation cube to change views. Picking is subject to the preview
mesh's tessellation.

In the plane list, select a plane's adjustment controls to tilt it by 1° around
X, Y or Z and recalculate its angles. Select two planes and use **Measure Plane
Angle** to measure the smaller 3D angle, the angle in the current view, or a
section along XY, XZ or YZ. A three-point angle uses the middle point as its
vertex.

In the angle list, select an angle's adjustment controls to move its complete
annotation in 1 mm steps or rotate it in 1° steps around X, Y or Z. These changes
affect annotation placement. **View Section** looks straight at the
construction. The project saves the measurement and its annotation placement.

Planes and angles can be renamed, hidden or deleted independently of the
bodies. Use **Save Project** to store the bodies, STEP results and measurements
in one `.quadloom` project. The export menu also writes STEP on its own or
measurements as CSV.

## DICOM Viewer

Open a DICOM image or a folder of slices. Pick a series if the folder contains
several. Wheel or left-drag browses, middle-drag adjusts the display window,
right-drag zooms, and Shift-drag pans. On a trackpad, use two-finger scroll,
pinch to zoom, and Option-drag to adjust the window. Press **Q** to place
the shared cursor, **L** for a length measurement, and **1–3** to focus a view.

The viewer uses SimpleITK to decode grayscale volumes. Geometrically
inconsistent stacks are rejected. DICOM sessions are separate from model
projects.

## Section polyline

Turn on a section in **Measure**, then use **Section Polyline** in the section
controls or press **F** and search for it. Click two or more points on the same
contour. Confirm millimetres if the source is STL. Press **Return** to finish or
**Esc** to cancel. **L** is the sum of straight segments, **C** is the chord
between the first and last points, and **h** is the signed peak offset from the
chord line. Reversing the point order or section normal reverses the sign.
Coincident endpoints give a zero chord and an undefined offset.

Save the project to keep the measured section. Use **Show Saved Section** in
the **Lengths** inspector to reopen it, or **Measurements CSV…** to export the
values in millimetres.

## Build and fonts

Open `Quadloom.code-workspace` and choose **▶ Launch BRSH Ruler** in VS Code.
From a terminal, use `./gui/launch.sh`, or `./gui/build.sh` to build only.
The build requires a macOS SimpleITK wheel (`python3 -m pip install SimpleITK`
in the build environment). Use `RULER_DICOM_PYTHON` for a different build Python
or `RULER_DICOM_SITE` to point to a compatible wheel's site-packages directory.
The app bundles its own DICOM runtime.

See `THREAD_RECONSTRUCTION.md` for command-line thread reconstruction.

Manrope, Geist, and Geist Mono are bundled from Google Fonts under the SIL Open
Font License 1.1. The license notices are in `Fonts/` and in the app bundle.
