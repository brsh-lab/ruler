"""Run with the Python runtime and geometry libraries bundled in Slicer."""

from pathlib import Path
import tempfile
import sys

import numpy as np
import SimpleITK as sitk
from vtkmodules.vtkFiltersCore import vtkFeatureEdges
from vtkmodules.vtkIOGeometry import vtkSTLReader

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from dicom_segment import export_surfaces


def test_named_surfaces(directory):
    masks = directory / "masks"
    masks.mkdir()
    output = directory / "output"
    output.mkdir()
    for label, start in (("vertebrae_T3", 3), ("vertebrae_L1", 15), ("femur_left", 24)):
        data = np.zeros((30, 20, 20), np.uint8)
        data[start:start + 5, 3:10, 4:14] = 1
        mask = sitk.GetImageFromArray(data)
        mask.SetSpacing((0.6, 1.3, 1.8))
        mask.SetOrigin((-30, 15, 44))
        mask.SetDirection((0., -1., 0., 1., 0., 0., 0., 0., 1.))
        sitk.WriteImage(mask, str(masks / (label + ".nii.gz")))

    assert export_surfaces(masks, output) == ["T3.stl", "L1.stl"]
    for name, z in (("T3", 53), ("L1", 74.6)):
        path = output / (name + ".stl")
        with path.open("rb") as file:
            assert b"SPACE=LPS" in file.read(80)
        reader = vtkSTLReader()
        reader.SetFileName(str(path))
        reader.Update()
        mesh = reader.GetOutput()
        assert mesh.GetNumberOfPolys() > 0
        edges = vtkFeatureEdges()
        edges.SetInputData(mesh)
        edges.FeatureEdgesOff()
        edges.NonManifoldEdgesOn()
        edges.BoundaryEdgesOn()
        edges.ManifoldEdgesOff()
        edges.Update()
        assert edges.GetOutput().GetNumberOfCells() == 0
        low = mesh.GetBounds()[::2]
        high = mesh.GetBounds()[1::2]
        np.testing.assert_allclose((np.array(low) + high) / 2, [-37.8, 20.1, z], atol=0.1)


def test_selection(directory):
    import json
    from dicom_segment import read_targets, TARGETS
    from totalsegmentator.map_to_binary import class_map
    assert set(TARGETS) <= set(class_map["total"].values())
    worker = directory / "selected"
    worker.mkdir()
    selection = worker / "targets.json"
    for bad in ([], ["../../file"], ["rib_left_13"], ["hip_left", "hip_left"], [1], {}):
        selection.write_text(json.dumps(bad))
        try:
            read_targets(worker)
        except ValueError:
            continue
        raise AssertionError(bad)
    requested = ["femur_left", "hip_right", "rib_right_12", "costal_cartilages", "vertebrae_S1"]
    selection.write_text(json.dumps(requested))
    for folder in ("masks", "retry-masks"):
        masks = worker / folder
        masks.mkdir()
        output = worker / (folder + "-output")
        output.mkdir()
        data = np.zeros((20,20,20), np.uint8)
        data[4:15, 5:16, 3:12] = 1
        mask = sitk.GetImageFromArray(data)
        for label in requested + ["rib_left_12", "femur_right", "vertebrae_L1"]:
            sitk.WriteImage(mask, str(masks / (label + ".nii.gz")))
        names = export_surfaces(masks, output, targets=read_targets(masks.parent))
        assert names == ["femur_left.stl","hip_right.stl","rib_right_12.stl","costal_cartilages.stl","S1.stl"]
        assert {file.name for file in output.glob("*.stl")} == set(names)
    print("PASS: installed model labels, selected-only surfaces, retry masks and invalid requests")


def test_step_preparation(directory):
    import hashlib
    import json
    from verify_global import stl_topology

    masks = directory / "synthetic"
    masks.mkdir()
    output = directory / "step"
    output.mkdir()
    z, y, x = np.mgrid[-32:33, -52:53, -52:53]
    ring = (np.hypot(x, y) - 26)**2 + (z * 1.3)**2 < 13**2
    ellipsoid = (x/39)**2 + (y/27)**2 + (z/17)**2 <= 1
    islands = ellipsoid | ((x-44)**2 + (y-35)**2 + z**2 < 9)
    thin = ellipsoid | ((x > 34) & (x < 49) & (abs(z) <= 1) & (abs(y) <= 4))
    for label, data in (("L1", ellipsoid), ("L2", ring), ("L3", islands),
                        ("L4", thin), ("L5", np.roll(ellipsoid, 14, axis=2))):
        mask = sitk.GetImageFromArray(data.astype(np.uint8))
        mask.SetSpacing((0.55, 0.55, 1.1))
        mask.SetDirection((0., -1., 0., 1., 0., 0., 0., 0., 1.))
        mask.SetOrigin((-100., 42., -13.))
        sitk.WriteImage(mask, str(masks / ("vertebrae_" + label + ".nii.gz")))
    assert len(export_surfaces(masks, output, prepare_step=True)) == 5
    report = json.loads((output / "quality.json").read_text())
    assert report["L3"]["components"] == 2 and report["L3"]["review"]
    assert report["L5"]["clipped"] and not report["L5"]["seed_faces"]
    assert report["L2"]["mask_errors"] < report["L2"]["original_errors"]
    assert stl_topology(output / "L2.stl")["euler"] == 0
    assert stl_topology(output / "L4.stl")["components"] == 1
    for name, info in report.items():
        assert info["mask_errors"] <= info["original_errors"]
        reference = output / (name + ".stl")
        seed = output / "step-seeds" / (hashlib.sha256(reference.read_bytes()).hexdigest() + ".stl")
        assert seed.is_file() == bool(info["seed_faces"])
        if seed.is_file():
            assert info["seed_faces"] < info["faces"]
            assert stl_topology(seed)["euler"] == stl_topology(reference)["euler"]
    assert report["L1"]["seed_faces"] > 0
    print("PASS: oblique grid, mask fidelity, channel, thin extension, islands and clipped scan", report)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test_named_surfaces(Path(directory))
        test_selection(Path(directory))
        test_step_preparation(Path(directory))
    print("PASS: named closed Slicer surfaces match patient-space mask geometry")
