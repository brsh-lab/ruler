# Licenses and third-party components

BRSH Ruler source and documentation are available under the [MIT License](LICENSE), except for the components listed below. File-level notices take precedence for those files.

- [quadriflow_cage.py](tools/quadriflow_cage.py) and [check_internal_sheet.py](tools/check_internal_sheet.py) run inside Blender and use its Python API. They are licensed under [GPL-3.0-or-later](LICENSES/GPL-3.0-or-later.txt).
- Manrope, Geist and Geist Mono are bundled under the SIL Open Font License 1.1. Their notices are in [gui/Fonts](gui/Fonts/).
- [Blender](https://www.blender.org/about/license/) is installed separately. Ruler invokes it in background mode for QuadriFlow and selected mesh-processing tasks.
- [SimpleITK](https://github.com/SimpleITK/SimpleITK/blob/main/LICENSE) is available under Apache 2.0. The optional DICOM viewer uses a separately obtained build dependency, which the build script packages in the local app.
- [OCP](https://github.com/CadQuery/OCP) is an optional dependency for STEP import, CAD, and independent conversion verification. OCP's generated bindings are under Apache 2.0. Open Cascade Technology is under LGPL 2.1 with the Open CASCADE exception. Check the notices in the exact runtime you distribute.

This repository contains source code. If redistributing a built app, include the required licenses and notices for all included runtimes and dependencies.
