"""Read DICOM into an LPS volume for the native viewer."""
import json
import math
import shutil
import sys
from pathlib import Path

import SimpleITK as sitk

MAX_IN_MEMORY_VOXELS = 134_217_728
MAX_MAPPED_VOXELS = 1_073_741_824
MAX_PLANE_PIXELS = 16_777_216
MAX_AXIS = 16_384
LABELS = {
    "modality": "0008|0060", "description": "0008|103e",
    "number": "0020|0011", "photometric": "0028|0004",
    "center": "0028|1050", "width": "0028|1051",
}


def value(reader, key):
    tag = LABELS[key]
    return reader.GetMetaData(tag).strip() if reader.HasMetaDataKey(tag) else ""


def series_at(selection):
    folder = selection if selection.is_dir() else selection.parent
    for uid in sitk.ImageSeriesReader.GetGDCMSeriesIDs(str(folder)) or ():
        paths = sitk.ImageSeriesReader.GetGDCMSeriesFileNames(str(folder), uid)
        if paths:
            yield uid, paths


def scan(selection):
    result = []
    for uid, paths in series_at(selection):
        reader = sitk.ImageFileReader()
        reader.SetFileName(paths[0])
        try:
            reader.ReadImageInformation()
        except RuntimeError:
            continue
        if reader.GetNumberOfComponents() != 1 or len(reader.GetSize()) > 3:
            continue
        frames = math.prod(reader.GetSize()[2:])
        result.append(dict(
            id=uid, count=len(paths) if len(paths) > 1 else frames,
            modality=value(reader, "modality"), description=value(reader, "description"),
            number=value(reader, "number"), preferred=str(selection) in paths,
        ))
    if not selection.is_dir() and not any(item["preferred"] for item in result):
        return []
    return result


def axial_grid(image):
    """Use a lossless permutation for axis-aligned data, otherwise reslice once."""
    image = sitk.DICOMOrient(image, "LPS")
    size, origin, spacing = image.GetSize(), image.GetOrigin(), image.GetSpacing()
    direction = image.GetDirection()
    if all(abs(direction[3 * i + j] - (1 if i == j else 0)) < 1e-5
           for i in range(3) for j in range(3)):
        return image

    corners = [image.TransformIndexToPhysicalPoint((x, y, z))
               for x in (0, size[0] - 1) for y in (0, size[1] - 1) for z in (0, size[2] - 1)]
    new_origin = [min(point[i] for point in corners) for i in range(3)]
    new_spacing = [1 / math.sqrt(sum((direction[3 * i + j] / spacing[j]) ** 2 for j in range(3)))
                   for i in range(3)]
    new_size = [max(1, math.ceil((max(point[i] for point in corners) - new_origin[i])
                                 / new_spacing[i]) + 1) for i in range(3)]
    check_size(new_size)
    return sitk.Resample(image, new_size, sitk.Transform(), sitk.sitkLinear,
                         new_origin, new_spacing, (1., 0., 0., 0., 1., 0., 0., 0., 1.),
                         float("nan"), sitk.sitkFloat32)


def check_size(size, limit=MAX_IN_MEMORY_VOXELS):
    if len(size) not in (2, 3) or min(size) < 1:
        raise ValueError("unsupported")
    if max(size) > MAX_AXIS or math.prod(sorted(size)[-2:]) > MAX_PLANE_PIXELS or math.prod(size) > limit:
        raise ValueError("size")


def series_files(selection, uid):
    paths = next((paths for candidate, paths in series_at(selection) if candidate == uid), None)
    if paths is None:
        raise ValueError("missing")
    header = sitk.ImageFileReader()
    header.SetFileName(paths[0])
    header.ReadImageInformation()
    if header.GetNumberOfComponents() != 1:
        raise ValueError("unsupported")
    dimensions = header.GetSize()
    stack_size = dimensions if len(paths) == 1 else (*dimensions[:2], len(paths))
    return paths, header, dimensions, stack_size


def native_image(paths, header, dimensions, limit=MAX_IN_MEMORY_VOXELS):
    if len(paths) == 1:
        header.SetOutputPixelType(sitk.sitkFloat32)
        image = header.Execute()
        if image.GetDimension() == 2:
            image = sitk.JoinSeries(image)
            if header.HasMetaDataKey("0020|0032") and header.HasMetaDataKey("0020|0037"):
                orientation, origin = geometry(header)
                x, y = orientation[:3], orientation[3:]
                z = (x[1] * y[2] - x[2] * y[1], x[2] * y[0] - x[0] * y[2], x[0] * y[1] - x[1] * y[0])
                image.SetOrigin(origin)
                image.SetDirection(tuple(value for row in zip(x, y, z) for value in row))
    else:
        reader = sitk.ImageSeriesReader()
        reader.SetFileNames(paths)
        reader.SetOutputPixelType(sitk.sitkFloat32)
        image = reader.Execute()
        # The reader warns but continues on irregular spacing.
        validate_stack(paths, image, dimensions)
    check_size(image.GetSize(), limit)
    if not all(math.isfinite(x) and x > 0 for x in image.GetSpacing()):
        raise ValueError("unsupported")

    inverted = value(header, "photometric") == "MONOCHROME1"
    if inverted:
        image = restore_intensity(image, header)
    return image, inverted


def read(selection, uid, out):
    paths, header, dimensions, stack_size = series_files(selection, uid)
    check_size(stack_size, MAX_MAPPED_VOXELS)
    window = preset_window(header)
    if math.prod(stack_size) > MAX_IN_MEMORY_VOXELS:
        if len(paths) == 1:
            raise ValueError("size")
        return stream_stack(paths, header, stack_size, window, out)
    image, inverted = native_image(paths, header, dimensions)
    image = axial_grid(image)
    if window is None:
        window = default_window(*intensity_range(image), value(header, "modality"))
    sitk.WriteImage(image, str(out / "volume.mhd"), False)
    return volume_header(header, image.GetSize(), image.GetSpacing(), image.GetOrigin(),
                         image.GetDirection(), window, inverted)


def preset_window(header):
    try:
        center, width = (float(value(header, key).split("\\", 1)[0]) for key in ("center", "width"))
        if math.isfinite(center) and math.isfinite(width) and width >= 1:
            return center, width
    except ValueError:
        pass
    return None


def restore_intensity(image, header):
    # GDCM converts MONOCHROME1 to MONOCHROME2 before applying rescale.
    bits = int(header.GetMetaData("0028|0101").strip())
    signed = int(header.GetMetaData("0028|0103").strip()) == 1
    slope = float(header.GetMetaData("0028|1053")) if header.HasMetaDataKey("0028|1053") else 1.0
    intercept = float(header.GetMetaData("0028|1052")) if header.HasMetaDataKey("0028|1052") else 0.0
    if bits not in range(1, 33) or not math.isfinite(slope) or not math.isfinite(intercept):
        raise ValueError("unsupported")
    reversal = (-1 if signed else (1 << bits) - 1) * slope + 2 * intercept
    return sitk.ShiftScale(image, -reversal, -1.0)


def intensity_range(image):
    stats = sitk.MinimumMaximumImageFilter()
    stats.Execute(image)
    return stats.GetMinimum(), stats.GetMaximum()


def default_window(low, high, modality):
    if math.isfinite(low) and math.isfinite(high):
        return (low + high) / 2, max(1, high - low)
    return (40, 400) if modality == "CT" else (0, 1000)


def volume_header(header, size, spacing, origin, direction, window, inverted):
    center, width = window
    return dict(size=size, spacing=spacing, origin=origin, direction=direction, center=center, width=width,
                inverted=inverted, modality=value(header, "modality"),
                calibrated=has_calibrated_spacing(header),
                patientGeometry=header.HasMetaDataKey("0020|0032") and header.HasMetaDataKey("0020|0037"))


def geometry(header):
    if not (header.HasMetaDataKey("0020|0037") and header.HasMetaDataKey("0020|0032")):
        raise ValueError("geometry")
    orientation = tuple(map(float, header.GetMetaData("0020|0037").split("\\")))
    position = tuple(map(float, header.GetMetaData("0020|0032").split("\\")))
    if len(orientation) != 6 or len(position) != 3 or not all(map(math.isfinite, orientation + position)):
        raise ValueError("geometry")
    return orientation, position


def signed_axis(direction):
    axis = max(range(3), key=lambda index: abs(direction[index]))
    sign = 1 if direction[axis] >= 0 else -1
    if any(abs(value - (sign if index == axis else 0)) > 1e-5 for index, value in enumerate(direction)):
        raise ValueError("large_oblique")
    return sign * (axis + 1)


def stream_stack(paths, header, storage_size, window, out):
    """Decode one image at a time in its stored order and map the result in Swift."""
    if len(header.GetSize()) == 3 and header.GetSize()[2] != 1:
        raise ValueError("unsupported")
    orientation, start = geometry(header)
    reader = sitk.ImageFileReader()
    reader.SetOutputPixelType(sitk.sitkFloat32)
    reader.SetFileName(paths[-1])
    reader.ReadImageInformation()
    _, end = geometry(reader)
    step = tuple((b - a) / (len(paths) - 1) for a, b in zip(start, end))
    dz = math.hypot(*step)
    if not dz > 0:
        raise ValueError("geometry")

    storage_directions = (orientation[:3], orientation[3:], tuple(component / dz for component in step))
    storage_axes = [signed_axis(vector) for vector in storage_directions]
    if {abs(axis) for axis in storage_axes} != {1, 2, 3}:
        raise ValueError("geometry")
    storage_spacing = (*header.GetSpacing()[:2], dz)
    if not all(value > 0 and math.isfinite(value) for value in storage_spacing):
        raise ValueError("geometry")
    size, spacing, origin = [0] * 3, [0.0] * 3, list(start)
    direction_columns = [None] * 3
    for signed, count, distance, vector in zip(storage_axes, storage_size, storage_spacing, storage_directions):
        axis = abs(signed) - 1
        size[axis], spacing[axis] = count, distance
        direction_columns[axis] = tuple(component if signed > 0 else -component for component in vector)
        if signed < 0:
            origin = [base + component * (count - 1) * distance for base, component in zip(origin, vector)]
    direction = tuple(value for row in zip(*direction_columns) for value in row)

    slice_bytes = storage_size[0] * storage_size[1] * 4
    if shutil.disk_usage(out).free < slice_bytes * (len(paths) + 1) + (64 << 20):
        raise ValueError("space")

    inverted = value(header, "photometric") == "MONOCHROME1"
    low, high = math.inf, -math.inf
    intermediate = out / "slice.mhd"
    with (out / "volume.raw").open("wb") as target:
        for index, path in enumerate(paths):
            reader.SetFileName(path)
            reader.ReadImageInformation()
            actual_orientation, position = geometry(reader)
            expected = tuple(base + delta * index for base, delta in zip(start, step))
            current_size = reader.GetSize()
            if (current_size[:2] != storage_size[:2]
                    or math.prod(current_size[2:]) != 1
                    or reader.GetNumberOfComponents() != 1
                    or math.dist(reader.GetSpacing()[:2], storage_spacing[:2]) > 1e-5
                    or math.dist(actual_orientation, orientation) > 0.001
                    or math.dist(position, expected) > max(0.2, dz * 0.08)
                    or (value(reader, "photometric") == "MONOCHROME1") != inverted):
                raise ValueError("geometry")
            image = reader.Execute()
            if inverted:
                image = restore_intensity(image, reader)
            if window is None:
                minimum, maximum = intensity_range(image)
                low, high = min(low, minimum), max(high, maximum)
            # The scratch file needs pixel bytes only.
            for key in image.GetMetaDataKeys():
                image.EraseMetaData(key)
            sitk.WriteImage(image, str(intermediate), False)
            with (out / "slice.raw").open("rb") as source:
                if source.seek(0, 2) != slice_bytes:
                    raise ValueError("read")
                source.seek(0)
                shutil.copyfileobj(source, target, 1 << 20)

    result = volume_header(header, size, spacing, origin, direction,
                           window or default_window(low, high, value(header, "modality")), inverted)
    result["storageAxes"] = storage_axes
    return result


def has_calibrated_spacing(header):
    try:
        spacing = tuple(map(float, header.GetMetaData("0028|0030").split("\\")))
        return len(spacing) == 2 and all(value > 0 and math.isfinite(value) for value in spacing)
    except (RuntimeError, ValueError):
        return False


def validate_stack(paths, image, dimensions):
    if len(dimensions) == 3 and dimensions[2] != 1:
        raise ValueError("unsupported")
    sitk_header = sitk.ImageFileReader()
    sitk_header.SetImageIO("GDCMImageIO")
    base_orientation = None
    for index, path in enumerate(paths):
        sitk_header.SetFileName(path)
        sitk_header.ReadImageInformation()
        if sitk_header.GetSize()[:2] != dimensions[:2]:
            raise ValueError("geometry")
        orientation, position = geometry(sitk_header)
        if base_orientation is None:
            base_orientation = orientation
        if math.dist(orientation, base_orientation) > 0.001:
            raise ValueError("geometry")
        expected = image.TransformIndexToPhysicalPoint((0, 0, index))
        if math.dist(position, expected) > max(0.2, image.GetSpacing()[2] * 0.08):
            raise ValueError("geometry")


def main():
    sitk.ProcessObject.SetGlobalDefaultNumberOfThreads(4)
    command, path, output, *options = sys.argv[1:]
    out = Path(output)
    try:
        selection = Path(path).resolve()
        result = scan(selection) if command == "scan" else read(selection, options[0], out)
        response = {"series" if command == "scan" else "header": result}
    except (RuntimeError, ValueError, OSError, IndexError) as error:
        # Keep file paths and metadata out of diagnostics.
        code = str(error) if isinstance(error, ValueError) else ""
        response = {"error": code if code in {"size", "missing", "unsupported", "geometry", "space", "large_oblique"} else "read"}
    (out / "result.json").write_text(json.dumps(response, allow_nan=False), encoding="utf-8")


if __name__ == "__main__":
    main()
