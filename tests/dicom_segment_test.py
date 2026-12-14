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


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test_named_surfaces(Path(directory))
    print("PASS: named closed Slicer surfaces match patient-space mask geometry")
