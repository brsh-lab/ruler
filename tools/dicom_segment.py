"""Segment the selected CT locally using the TotalSegmentator runtime in 3D Slicer."""

import fcntl
import json
import os
import platform
from pathlib import Path
import signal
import sys
from tempfile import TemporaryDirectory


VERTEBRAE = {
    **{f"vertebrae_{region}{index}": f"{region}{index}"
       for region, count in (("C", 7), ("T", 12), ("L", 5))
       for index in range(1, count + 1)},
    "sacrum": "Sacrum",
}


TARGETS = {
    **VERTEBRAE, "vertebrae_S1": "S1",
    **{f"{part}_{side}": f"{part}_{side}"
       for part in ("femur", "hip", "humerus", "scapula", "clavicula")
       for side in ("left", "right")},
    **{f"rib_{side}_{n}": f"rib_{side}_{n}"
       for side in ("left", "right") for n in range(1, 13)},
    **{part: part for part in ("sternum", "costal_cartilages", "skull")},
}


def read_targets(worker):
    path = worker / "targets.json"
    if not path.exists():
        return VERTEBRAE
    labels = json.loads(path.read_text(encoding="utf-8"))
    if (not isinstance(labels, list) or not labels
            or any(not isinstance(label, str) or label not in TARGETS for label in labels)
            or len(set(labels)) != len(labels)):
        raise ValueError("Invalid segmentation targets")
    return {label: TARGETS[label] for label in labels}


def prepare_weights(quality):
    from totalsegmentator.config import get_weights_dir
    from totalsegmentator.libs import download_pretrained_weights

    # The standard TotalSegmentator task prepares all five model groups and
    # uses model 298 to crop the requested region before detailed inference.
    models = (291, 292, 293, 294, 295, 298) if quality == "accurate" else (297, 298)
    directory = get_weights_dir()
    if all(model_folder(directory, m) for m in models):
        return
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / ".ruler-weights.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for model in models:
            if model_folder(directory, model):
                continue
            with TemporaryDirectory(dir=directory, prefix=".ruler-model-") as staging:
                os.environ["TOTALSEG_WEIGHTS_PATH"] = staging
                try:
                    download_pretrained_weights(model)
                    folder = model_folder(Path(staging), model)
                    if folder is None:
                        raise RuntimeError(f"Missing checkpoint for model {model}")
                    folder.rename(directory / folder.name)
                finally:
                    os.environ["TOTALSEG_WEIGHTS_PATH"] = str(directory)


def model_folder(directory, model):
    for folder in directory.glob(f"Dataset{model}_*"):
        for checkpoint in folder.glob("*/fold_0/checkpoint_final.pth"):
            if checkpoint.stat().st_size > 0 and (checkpoint.parent.parent / "plans.json").is_file():
                return folder
    return None


def disable_http():
    import requests
    import urllib.request

    def deny(*args, **kwargs):
        raise RuntimeError("HTTP is disabled while processing CT data.")

    requests.sessions.Session.request = deny
    urllib.request.urlopen = deny


def reconstruct_segmentation(source, series, worker, quality, robust=False):
    disable_http()
    import numpy as np
    import SimpleITK as sitk
    import torch
    from totalsegmentator import python_api
    from dicom_volume import check_size, geometry, has_calibrated_spacing, native_image, series_files, value

    # Keep upstream configuration and usage statistics unchanged.
    python_api.send_usage_stats = lambda *_args, **_kwargs: None
    sitk.ProcessObject.SetGlobalDefaultNumberOfThreads(4)
    nifti = worker / "ct.nii"
    if not robust:
        paths, header, dimensions, stack = series_files(source, series)
        limit = 268_435_456
        check_size(stack, limit)
        geometry(header)
        if value(header, "modality") != "CT" or not has_calibrated_spacing(header):
            raise ValueError("A calibrated CT series is required")
        scan, _ = native_image(paths, header, dimensions, limit)
        if not np.isfinite(sitk.GetArrayViewFromImage(scan)).all():
            data = np.nan_to_num(sitk.GetArrayFromImage(scan), copy=False, nan=-1024, posinf=-1024, neginf=-1024)
            sanitized = sitk.GetImageFromArray(data)
            sanitized.CopyInformation(scan)
            scan = sanitized
            del data
        sitk.WriteImage(scan, str(nifti))
        del scan
    output = worker / ("retry-masks" if robust else "masks")
    output.mkdir()
    device = "mps" if platform.machine() == "arm64" and torch.backends.mps.is_available() else "cpu"
    print(f"Running TotalSegmentator on {device}.", flush=True)
    # Use nnU-Net's own sequential file pipeline in this isolated worker.
    # Its default multiprocessing manager requires a local socket even for one scan.
    from nnunetv2.inference.predict_from_raw_data import nnUNetPredictor
    sequential = getattr(nnUNetPredictor, "predict_from_files_sequential", None)
    if sequential is not None:
        def predict(self, inputs, outputs, **options):
            if options.pop("num_parts", 1) != 1 or options.pop("part_id", 0) != 0:
                raise ValueError("Unexpected distributed prediction")
            options.pop("num_processes_preprocessing", None)
            options.pop("num_processes_segmentation_export", None)
            return sequential(self, inputs, outputs, **options)
        nnUNetPredictor.predict_from_files = predict
    subset = "roi_subset_robust" if robust else "roi_subset"
    python_api.totalsegmentator(nifti, output, task="total", **{subset: list(read_targets(worker))},
                               fast=quality == "fast", device=device, nr_thr_saving=1)
    return output


def mask_errors(surface, geometry, pixels):
    """Count changed voxel centres in the original, possibly oblique CT grid."""
    import numpy as np
    from vtkmodules.util.numpy_support import vtk_to_numpy
    from vtkmodules.vtkCommonTransforms import vtkTransform
    from vtkmodules.vtkFiltersGeneral import vtkTransformPolyDataFilter
    from vtkmodules.vtkImagingStencil import vtkPolyDataToImageStencil, vtkImageStencilToImage

    inverse = vtkTransform()
    inverse.SetMatrix(geometry)
    inverse.Inverse()
    grid = vtkTransformPolyDataFilter()
    grid.SetTransform(inverse)
    grid.SetInputData(surface)
    stencil = vtkPolyDataToImageStencil()
    stencil.SetInputConnection(grid.GetOutputPort())
    z, y, x = pixels.shape
    stencil.SetOutputWholeExtent(0, x-1, 0, y-1, 0, z-1)
    image = vtkImageStencilToImage()
    image.SetInputConnection(stencil.GetOutputPort())
    image.SetInsideValue(1)
    image.SetOutsideValue(0)
    image.SetOutputScalarTypeToUnsignedChar()
    image.Update()
    restored = vtk_to_numpy(image.GetOutput().GetPointData().GetScalars()).reshape(pixels.shape)
    return int(np.count_nonzero(restored != pixels))


def write_surface(surface, path):
    from vtkmodules.vtkIOGeometry import vtkSTLWriter
    writer = vtkSTLWriter()
    writer.SetFileTypeToBinary()
    writer.SetHeader("BRSH Ruler / 3D Slicer. SPACE=LPS")
    writer.SetFileName(str(path))
    writer.SetInputData(surface)
    if writer.Write() != 1:
        raise RuntimeError("Could not write surface")


def preserves_shells(original, candidate):
    import subprocess
    from verify_global import stl_topology
    try:
        a, b = stl_topology(original), stl_topology(candidate)
        if (not a["closed_oriented_edges"] or not b["closed_oriented_edges"]
                or a["components"] != 1 or b["components"] != 1 or a["euler"] != b["euler"]
                or a["signed_volume_mm3"] * b["signed_volume_mm3"] <= 0):
            return False
        tool = Path(__file__).resolve().parents[1] / "build/ou-check"
        return subprocess.run([tool, candidate, candidate.with_suffix(".json")],
                              stdout=subprocess.DEVNULL, timeout=30).returncode == 0
    except (ValueError, AssertionError, OSError, subprocess.TimeoutExpired):
        return False


def prepare_step_mesh(surface, reference, clipped):
    """Build a disposable QuadriFlow seed. Never replace the patient-space STL."""
    import hashlib
    import subprocess
    from vtkmodules.vtkFiltersCore import vtkDecimatePro, vtkQuadricDecimation
    from vtkmodules.vtkIOGeometry import vtkSTLWriter
    from verify_global import stl_topology

    report = {"clipped": clipped, "faces": surface.GetNumberOfPolys(), "seed_faces": 0}
    directory = reference.parent / "step-seeds"
    directory.mkdir(exist_ok=True)
    tools = Path(__file__).resolve().parents[1] / "build"
    try:
        topology = stl_topology(reference)
        report["components"] = topology["components"]
        if not topology["closed_oriented_edges"] or topology["components"] != 1:
            report["review"] = True
            return report
        if clipped or report["faces"] < 4000:
            return report
        with TemporaryDirectory(dir=directory) as work:
            folder = Path(work)
            def passed(tool, *args):
                result = subprocess.run([tools / tool, *args, folder / (tool + ".json")],
                                        stdout=subprocess.DEVNULL, timeout=30)
                return result.returncode == 0

            if not passed("ou-check", reference):
                report["review"] = True
                return report
            for reduction in (0.65, 0.5, 0.25):
                reducer = vtkDecimatePro() if reduction == 0.65 else vtkQuadricDecimation()
                reducer.SetInputData(surface)
                if isinstance(reducer, vtkDecimatePro):
                    reducer.PreserveTopologyOn()
                    reducer.SplittingOff()
                    reducer.BoundaryVertexDeletionOff()
                reducer.SetTargetReduction(reduction)
                reducer.Update()
                reduced = reducer.GetOutput()
                if not 0 < reduced.GetNumberOfPolys() < 0.9 * report["faces"]:
                    continue
                folder = Path(work) / str(reduction)
                folder.mkdir()
                seed = folder / "seed.stl"
                writer = vtkSTLWriter()
                writer.SetFileTypeToBinary()
                writer.SetFileName(str(seed))
                writer.SetInputData(reduced)
                if writer.Write() != 1:
                    continue
                new = stl_topology(seed)
                if (not new["closed_oriented_edges"] or new["components"] != 1
                        or new["euler"] != topology["euler"]
                        or new["signed_volume_mm3"] * topology["signed_volume_mm3"] <= 0):
                    continue
                if passed("ou-check", seed) and passed("ou-bounds", reference, seed, "0.12"):
                    key = hashlib.sha256(reference.read_bytes()).hexdigest()
                    seed.replace(directory / (key + ".stl"))
                    report.update(seed_faces=new["faces"], seed_limit_mm=0.12)
                    break
    except (AssertionError, ValueError, OSError, subprocess.TimeoutExpired) as error:
        report["review"] = True
        print("STEP seed skipped:", type(error).__name__, flush=True)
    return report


def export_surfaces(mask_directory, output_directory, prepare_step=False, targets=None):
    import numpy as np
    import SimpleITK as sitk
    from vtkmodules.util.numpy_support import numpy_to_vtk
    from vtkmodules.vtkCommonMath import vtkMatrix4x4
    import vtkmodules.vtkCommonDataModel  # Register vtkImageData before Slicer wraps its subclass.
    from vtkSegmentationCorePython import (
        vtkBinaryLabelmapToClosedSurfaceConversionRule,
        vtkOrientedImageData,
        vtkSegment,
    )

    rule = vtkBinaryLabelmapToClosedSurfaceConversionRule()
    # Apply Slicer's surface smoothing once, before both display and STL export.
    rule.SetConversionParameter("Smoothing factor", "0.75")
    source = rule.GetSourceRepresentationName()
    target = rule.GetTargetRepresentationName()
    written = []
    reports = {}
    for label, name in (VERTEBRAE if targets is None else targets).items():
        path = mask_directory / (label + ".nii.gz")
        if not path.is_file():
            continue
        mask = sitk.ReadImage(str(path), sitk.sitkUInt8)
        foreground = sitk.GetArrayViewFromImage(mask)
        axes = [np.flatnonzero(foreground.any(axis=other)) for other in ((0, 1), (0, 2), (1, 2))]
        if not axes[0].size:
            continue
        low = tuple(int(axis[0]) for axis in axes)
        size = tuple(int(axis[-1]) + 1 - start for axis, start in zip(axes, low))
        clipped = any(start == 0 or start + n == total for start, n, total in zip(low, size, mask.GetSize()))
        del foreground
        mask = sitk.ConstantPad(sitk.RegionOfInterest(mask, size, low), [1]*3, [1]*3, 0)
        pixels = np.ascontiguousarray(sitk.GetArrayViewFromImage(mask))

        labelmap = vtkOrientedImageData()
        labelmap.SetDimensions(*mask.GetSize())
        labelmap.GetPointData().SetScalars(numpy_to_vtk(pixels.ravel(), deep=True))
        geometry = vtkMatrix4x4()
        direction, spacing = mask.GetDirection(), mask.GetSpacing()
        for row, origin in enumerate(mask.GetOrigin()):
            geometry.SetElement(row, 3, origin)
            for column, step in enumerate(spacing):
                geometry.SetElement(row, column, direction[3 * row + column] * step)
        labelmap.SetGeometryFromImageToWorldMatrix(geometry)

        def reconstruct(factor):
            # Each trial starts from the same label map, never a smoothed mesh.
            rule.SetConversionParameter("Smoothing factor", str(factor))
            segment = vtkSegment()
            segment.SetName(name)
            segment.SetLabelValue(1)
            segment.AddRepresentation(source, labelmap)
            if not rule.Convert(segment):
                raise RuntimeError(f"Slicer failed to build closed surface for {name}")
            mesh = segment.GetRepresentation(target)
            if mesh is None or mesh.GetNumberOfPolys() == 0:
                raise RuntimeError(f"Slicer generated an empty surface for {name}")
            return mesh

        filename = name + ".stl"
        path = output_directory / filename
        surface = reconstruct(0.75)
        write_surface(surface, path)
        if prepare_step:
            initial = errors = mask_errors(surface, geometry, pixels)
            if not clipped and initial > 0.005 * np.count_nonzero(pixels):
                candidate = reconstruct(0.45)
                changed = mask_errors(candidate, geometry, pixels)
                if changed < initial * 0.8:
                    with TemporaryDirectory(dir=output_directory) as work:
                        trial = Path(work) / filename
                        write_surface(candidate, trial)
                        if preserves_shells(path, trial):
                            trial.replace(path)
                            surface, errors = candidate, changed
        with (output_directory / filename).open("rb") as stl:
            header = stl.read(84)
            count = int.from_bytes(header[80:84], "little")
            if not count or os.fstat(stl.fileno()).st_size != 84 + 50 * count:
                raise RuntimeError(f"Incomplete STL for {name}")
        written.append(filename)
        if prepare_step:
            reports[name] = prepare_step_mesh(surface, path, clipped)
            reports[name].update(original_errors=initial, mask_errors=errors,
                                 foreground=int(np.count_nonzero(pixels)))
    if prepare_step:
        (output_directory / "quality.json").write_text(json.dumps(reports), encoding="utf-8")
    return written


def main():
    action, quality, *arguments = sys.argv[1:]
    if quality not in ("accurate", "fast"):
        raise ValueError("Unknown segmentation quality")
    if action == "probe":
        from importlib.util import find_spec

        for module in ("totalsegmentator", "torch", "SimpleITK", "vtkSegmentationCorePython"):
            if find_spec(module) is None:
                raise RuntimeError(f"Missing Slicer dependency: {module}")
        return
    if action == "prepare":
        prepare_weights(quality)
        if model_folder(Path(os.environ["TOTALSEG_WEIGHTS_PATH"]), 297):
            (Path(os.environ["TMPDIR"]) / "retry-ready").touch()
        return
    destination = Path(arguments[-1])
    if action in ("segment", "predict", "retry"):
        source, series, worker, _ = arguments
        masks = reconstruct_segmentation(Path(source), series, Path(worker), quality, robust=action == "retry")
        if action != "segment":
            return
        models = export_surfaces(masks, destination, targets=read_targets(Path(worker)))
    elif action in ("surface", "surface-step"):
        masks = Path(arguments[0])
        models = export_surfaces(masks, destination, prepare_step=action == "surface-step",
                                 targets=read_targets(masks.parent))
    else:
        raise ValueError("Unknown segmentation command")
    (destination / "surfaces.json").write_text(json.dumps(models), encoding="utf-8")


def stop(_number, _frame):
    raise KeyboardInterrupt


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    if sys.argv[1:2] in (["segment"], ["predict"], ["retry"], ["prepare"], ["surface"], ["surface-step"]):
        import traceback

        exit_code = 0
        try:
            main()
        except SystemExit as error:
            print(error, file=sys.stderr)
            exit_code = 1
        except KeyboardInterrupt:
            exit_code = 130
        except Exception:
            traceback.print_exc()
            exit_code = 1
        finally:
            sys.stdout.flush()
            sys.stderr.flush()
            # Prediction and surface files are closed at this point. Some Slicer builds
            # stall while shutting down PyTorch under Rosetta after inference returns.
            os._exit(exit_code)
    else:
        main()
