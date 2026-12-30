"""Run with the Python interpreter that provides the optional Open Cascade bindings."""

import importlib.util
from pathlib import Path
from tempfile import TemporaryDirectory

MODULE = Path(__file__).resolve().parents[1] / "tools" / "cad_workspace.py"
spec = importlib.util.spec_from_file_location("mtbo_cad", MODULE)
cad = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cad)


def test_workspace(directory):
    def run(action, *inputs, values=(), name=None, segments=(), programs=(), surface_points=(), trim=None,
            outlines=(), brush=()):
        destination = directory / str(len(list(directory.iterdir())))
        destination.mkdir()
        response = cad.run({"action": action, "inputs": inputs, "values": values, "name": name,
                            "segments": segments, "programs": programs, "surfacePoints": surface_points,
                            "modelTrim": trim, "outlines": outlines, "brush": brush}, destination)
        return response, destination

    def step(folder, name, index=0):
        return {"name": name, "path": folder / f"{index}.step"}

    box, box_folder = run("box", name="Box", values=[0, 0, 0, 10, 10, 10])
    assert abs(box["bodies"][0]["volume"] - 1000) < 1e-7
    assert (box_folder / "0.obj").stat().st_size > 0
    original = step(box_folder, "Box")
    _, read_folder = run("readSTEP", original)
    _, imported = run("import", step(read_folder, "Box"))
    _, saved = run("export", step(imported, "Box"))
    assert (saved / "export.step").read_bytes() == original["path"].read_bytes()
    opened, _ = run("import", original, {"name": "Bad file", "path": directory / "missing.step"})
    assert len(opened["bodies"]) == 1 and len(opened["failures"]) == 1
    face = cad.BRepBuilderAPI_MakeFace(
        cad.gp_Pln(cad.gp_Pnt(0, 0, 20), cad.gp_Dir(0, 0, 1)), -3, 3, -2, 2).Face()
    face_file = directory / "open-surface.step"
    cad.write_step(face, face_file)
    surface = {"name": "Sheet", "path": face_file}
    loaded, surface_folder = run("readSTEP", surface)
    assert len(loaded["bodies"]) == 1 and loaded["bodies"][0]["volume"] == 0
    assert (surface_folder / "0.obj").stat().st_size > 0
    _, models = run("exportModels", original, step(surface_folder, "Sheet"))
    compound = cad.read_step(models / "export.step")
    assert len(cad.solids(compound)) == 1
    assert cad.TopExp_Explorer(compound, cad.TopAbs_FACE, cad.TopAbs_SOLID).More()
    mixed, _ = run("readSTEP", {"name": "Mixed", "path": models / "export.step"})
    assert len(mixed["bodies"]) == 1 and mixed["bodies"][0]["bounds"][5] >= 20
    pieces, split_folder = run("split", original, values=[0, 0, 1, 0, 0, 1])
    assert sorted(round(body["volume"]) for body in pieces["bodies"]) == [400, 600]
    box_section, _ = run("cutSection", original, values=[0, 0, 1, 0, 0, 1])
    paths = box_section["sectionPaths"]
    assert len(paths) == 4
    assert all(abs(z - 1) < 1e-7 and abs(max(abs(x), abs(y)) - 5) < 1e-7
               for path in paths for x, y, z in path)
    first, second = step(split_folder, "Lower"), step(split_folder, "Upper", 1)
    rotated, _ = run("rotate", first, second, values=[0, 0, 0, 0, 1, 0, 90])
    assert sorted(round(body["volume"]) for body in rotated["bodies"]) == [400, 600]
    assert abs(rotated["bodies"][0]["bounds"][0] - (-5)) < 1e-7
    assert abs(rotated["bodies"][1]["bounds"][0] - 1) < 1e-7
    moved, _ = run("move", first, second, values=[3, 2, 1])
    assert abs(moved["bodies"][1]["bounds"][2] - 2) < 1e-7
    cylinder, cylinder_folder = run("cylinder", name="Cutter", values=[0, 0, 0, 2, 12])
    assert cylinder["bodies"]
    cutter = step(cylinder_folder, "Cutter")
    start, end = [11, -7, 18], [14, -3, 30]
    diameter = 6
    trajectory, trajectory_dir = run("trajectoryCylinder", original, values=start + end + [diameter],
                                     name="DICOM cylinder")
    parent, solid = trajectory["bodies"]
    assert parent["source"] == 0 and solid["source"] is None
    length = cad.math.dist(start, end)
    assert abs(solid["volume"] - cad.math.pi * (diameter / 2) ** 2 * length) < 1e-7
    axis = [(b - a) / length for a, b in zip(start, end)]
    extent = [(diameter / 2) * cad.math.sqrt(1 - component ** 2) for component in axis]
    expected = ([min(a, b) - r for a, b, r in zip(start, end, extent)]
                + [max(a, b) + r for a, b, r in zip(start, end, extent)])
    assert cad.math.dist(solid["bounds"], expected) < 1e-6
    _, standalone = run("export", step(trajectory_dir, "DICOM cylinder", 1))
    assert len(cad.validated(cad.read_step(standalone / "export.step"))) == 1
    try:
        run("trajectoryCylinder", values=start + start + [diameter], name="Degenerate")
    except cad.CADError as error:
        assert str(error) == "dimensions"
    else:
        raise AssertionError("A zero-length trajectory produced a body")

    curved_section, _ = run("cutSection", cutter, values=[0, 0, 0, 0, 0, 1])
    assert sum(map(len, curved_section["sectionPaths"])) > 20
    assert all(abs(cad.math.hypot(x, y) - 2) < 1e-7 and abs(z) < 1e-7
               for path in curved_section["sectionPaths"] for x, y, z in path)
    difference, difference_folder = run("subtract", original, cutter)
    assert abs(difference["bodies"][0]["volume"] - (1000 - 40 * cad.math.pi)) < 1e-6
    parameters = [0, 0, 4, 0, 0, 0, 4, 1, 6, 0, 2]
    sleeve, sleeve_dir = run("sleeve", values=parameters, name="Sleeve")
    assert abs(sleeve["bodies"][0]["volume"] - 30 * cad.math.pi) < 1e-6
    section, _ = run("cutSection", step(sleeve_dir, "Sleeve"), values=[0, 0, 7, 0, 0, 1])
    radii = [cad.math.hypot(x, y) for path in section["sectionPaths"] for x, y, _ in path]
    assert radii and abs(min(radii) - 2) < 1e-7 and abs(max(radii) - 3) < 1e-7
    attached, attached_dir = run("sleeve", original, values=parameters)
    assert abs(attached["bodies"][0]["volume"] - (1000 - 10 * cad.math.pi)) < 1e-6
    assert len(cad.validated(cad.read_step(attached_dir / "0.step"))) == 1

    angled = [0, 0, 4, 1, 1, 0, 4, 1, 6, 0, 2]
    tilted, _ = run("sleeve", original, values=angled)
    assert tilted["bodies"][0]["bounds"][5] > 9
    relief, relief_dir = run("box", name="Relief", values=[3.5, 0, 8, 2, 8, 8])
    trimmed_sleeve, _ = run("sleeve", original, step(relief_dir, "Relief"), values=parameters)
    assert trimmed_sleeve["bodies"][0]["volume"] < attached["bodies"][0]["volume"]

    for invalid_sleeve, expected in (([20, 0, 4, 20, 0, 0] + parameters[6:], "sleeve_axis"),
                                     (parameters[:9] + [10, 2], "fuse_disconnected")):
        try:
            run("sleeve", original, values=invalid_sleeve)
        except cad.CADError as error:
            assert str(error) == expected
        else:
            raise AssertionError("A detached sleeve was applied to the guide")

    def loop(points):
        return list(zip(points, points[1:] + points[:1]))

    outline = [[0, 0, 0], [4, 0, 0], [4, 4, 0], [2, 1, 0], [0, 4, 0]]
    prism, prism_folder = run("extrude", values=[0, 0, 1, -12, 1], name="Profile", segments=loop(outline))
    assert abs(prism["bodies"][0]["volume"] - 120) < 1e-7
    assert all(abs(a - b) < 1e-7 for a, b in zip(prism["bodies"][0]["bounds"], [0, 0, -6, 4, 4, 6]))
    trimmed, _ = run("subtract", original, step(prism_folder, "Profile"))
    assert abs(trimmed["bodies"][0]["volume"] - 900) < 1e-7

    # A planar profile normal to X with a curved edge exports valid non-faceted STEP.
    curved = loop([[3, 0, 0], [3, 4, 0], [3, 4, 4], [3, 0, 4]])
    curved[2] = [[3, 4, 4], [3, 3, 5], [3, 1, 5], [3, 0, 4]]
    smooth, smooth_folder = run("extrude", values=[1, 0, 0, 2, 0], name="Curved profile", segments=curved)
    assert 32 < smooth["bodies"][0]["volume"] < 40
    spline = (smooth_folder / "0.step").read_text()
    assert "B_SPLINE_CURVE" in spline or "BEZIER_CURVE" in spline

    crossed = loop([[0, 0, 0], [4, 4, 0], [4, 0, 0], [0, 4, 0]])
    try:
        run("extrude", values=[0, 0, 1, 2, 0], name="Crossed profile", segments=crossed)
    except cad.CADError as error:
        assert str(error) == "profile"
    else:
        raise AssertionError("Crossed profile passed OCCT validation")

    def angled_sections(start):
        first = [[start, 0, 0], [5, 0, 0], [5, 4, 0], [start, 4, 0]]
        angle = cad.math.pi / 6
        second = [[x * cad.math.cos(angle), y, x * cad.math.sin(angle)] for x, y, _ in first]
        return [loop(first), loop(second)]

    batch, batch_folder = run("buildFeatures", programs=[
        {"name": "Free profiles at 30 degrees", "sections": angled_sections(1)},
        {"name": "Matched hinge at 30 degrees", "sections": angled_sections(0)},
    ])
    assert len(batch["bodies"]) == 2
    assert abs(batch["bodies"][0]["volume"] - 24) < 1e-7
    assert abs(batch["bodies"][1]["volume"] - 25) < 1e-7
    assert len(cad.validated(cad.read_step(batch_folder / "1.step"))) == 1
    try:
        run("buildFeatures", programs=[{"name": "Crossing profiles", "sections": angled_sections(-1)}])
    except cad.CADError as error:
        assert str(error) == "loft"
    else:
        raise AssertionError("Intersecting profile interiors passed loft validation")

    _, distant_folder = run("move", original, values=[0, 30, 0])
    distant = step(distant_folder, "Outside the blade")
    line = [[[-1, -1, 25], [1, -1, 25]]]
    straight, straight_folder = run("knife", original, distant, values=[0, 0, 1, 1], segments=line)
    assert [body["source"] for body in straight["bodies"]] == [0, 0]
    assert sorted(round(body["volume"]) for body in straight["bodies"]) == [400, 600]
    assert all(len(cad.validated(cad.read_step(straight_folder / f"{i}.step"))) == 1 for i in range(2))

    polyline = [[[-7, -2, 30], [0, 1, 30]], [[0, 1, 30], [7, -2, 30]]]
    curved = [[[-7, -2, 30], [-5, -2, 30], [-2, 1, 30], [0, 1, 30]],
              [[0, 1, 30], [2, 1, 30], [5, -2, 30], [7, -2, 30]]]
    for stroke in (polyline, curved):
        pieces, _ = run("knife", original, values=[0, 0, 1, 0], segments=stroke)
        assert len(pieces["bodies"]) == 2
        assert abs(sum(body["volume"] for body in pieces["bodies"]) - 1000) < 1e-7

    for bad in (line, [[[-6, 5, 25], [6, 5, 25]]]):
        try:
            run("knife", original, values=[0, 0, 1, 0], segments=bad)
        except cad.CADError as error:
            assert str(error) == "knife_no_split"
        else:
            raise AssertionError("A short or tangent stroke split the box")

    def guide_loop(points):
        return list(zip(points, points[1:] + points[:1]))

    front = guide_loop([[-4, 0, 0], [4, 0, 0], [4, 0, 7], [-4, 0, 7]])
    side = guide_loop([[-5, 3, 0], [-5, 6, 0], [-5, 6, 7], [-5, 3, 7]])
    guide_dir = directory / "cut-guide"
    guide_dir.mkdir()
    guide = cad.run({
        "action": "cutGuide", "inputs": [original], "name": "Cut guide",
        "outlines": [front, side], "values": [0, 1, 0, 7, 1, 0, 0, 10, 0, 0, 1, 0, 0, 1],
    }, guide_dir)
    result = guide["bodies"][0]
    assert abs(result["volume"] - 80) < 1e-7
    assert all(abs(a - b) < 1e-7 for a, b in zip(result["bounds"], [-4, 3, 1, 4, 6, 7]))
    assert len(cad.validated(cad.read_step(guide_dir / "0.step"))) == 1

    plane_points = [[[x, y, 5], [0, 0, 1]] for x, y in [(-3, -2), (-1, 1), (1, 1), (3, -2)]]
    curved_points = [[[2 * cad.math.cos(a), 2 * cad.math.sin(a), 1.1 * cad.math.sin(1.5 * a)],
                      [cad.math.cos(a), cad.math.sin(a), 0]] for a in (0, .35, .7, 1.05, 1.4, 1.75)]
    for source, points, dimensions in [(original, plane_points, [1.5, 0.8]),
                                       (cutter, curved_points, [1.2, 0.5])]:
        before = source["path"].read_bytes()
        result, folder = run("surfaceArch", source, name="Arch", values=dimensions, surface_points=points)
        assert len(result["bodies"]) == 1 and result["bodies"][0]["volume"] > 0
        arch_step = folder / "0.step"
        arch = cad.validated(cad.read_step(arch_step))[0]
        assert "B_SPLINE_SURFACE" in arch_step.read_text()
        overlap = cad.BRepAlgoAPI_Common(arch, cad.read_step(source["path"]))
        assert overlap.IsDone() and cad.volume(overlap.Shape()) < 1e-6
        assert source["path"].read_bytes() == before

    try:
        run("surfaceArch", original, name="Duplicate", values=[2, 1], surface_points=[plane_points[0]] * 3)
    except cad.CADError as error:
        assert str(error) == "arch_points"
    else:
        raise AssertionError("Duplicate arch points passed validation")

    # Check that the new surface patch follows a curved STEP face and can end flush at a plane.
    depth = cad.math.sqrt(4 - 0.6 ** 2)
    outline = loop([[depth, -0.6, -3], [depth, 0.6, -3], [depth, 0.6, 3], [depth, -0.6, 3]])
    original_bytes = cutter["path"].read_bytes()
    patch, folder = run("surfacePatch", cutter, name="Patch", segments=outline,
                        values=[1, 0, 0, 0.45, depth, depth], trim=[0, 0, 0, 0, 0, 1])
    assert len(patch["bodies"]) == 1
    result = patch["bodies"][0]
    assert abs(result["volume"] - 1.2 * 3 * 0.45) < 1e-6
    assert abs(result["bounds"][0] - depth) < 1e-6 and abs(result["bounds"][3] - 2.45) < 1e-6
    assert abs(result["bounds"][2]) < 1e-6 and abs(result["bounds"][5] - 3) < 1e-6
    saved_patch = cad.validated(cad.read_step(folder / "0.step"))[0]
    overlap = cad.BRepAlgoAPI_Common(saved_patch, cad.read_step(cutter["path"]))
    assert overlap.IsDone() and cad.volume(overlap.Shape()) < 1e-6
    assert cutter["path"].read_bytes() == original_bytes

    main_outline = loop([[-3, -3, 0], [3, -3, 0], [3, 3, 0], [-3, 3, 0]])
    cross_outline = loop([[-1, 50, -2], [1, 50, -2], [1, 50, 2], [-1, 50, 2]])
    for mode, expected in [(0, [24, 120]), (1, [24])]:
        combined, _ = run("combineSketches", values=[4, mode, 0, 0, 1, 0, 1, 0],
                          name="Cross profiles", outlines=[main_outline, cross_outline])
        assert sorted(round(item["volume"]) for item in combined["bodies"]) == expected

    cut_solid, _ = run("sectionSolid", cutter, name="Cut face", values=[0, 0, 0, 0, 0, 1, -1.25])
    exact_section = cut_solid["bodies"][0]
    assert abs(exact_section["volume"] - 5 * cad.math.pi) < 1e-7
    assert exact_section["bounds"][2] == -1.25 and exact_section["bounds"][5] == 0

    paint = [{"radius": 1, "erase": False, "points": [[-3, 0, 5], [0, 0, 5], [3, 0, 5]]},
             {"radius": 0.45, "erase": True, "points": [[0, 0, 5]]},
             {"radius": 0.6, "erase": False, "points": [[-2, 3.5, 5]]}]
    painted, _ = run("paintSolid", original, name="Paint", values=[0, 0, 1, 0.8, 5, 5], brush=paint)
    painted_volumes = sorted(item["volume"] for item in painted["bodies"])
    band_area = 12 + cad.math.pi * (1 - 0.45 ** 2)
    assert len(painted_volumes) == 2
    assert abs(painted_volumes[0] - 0.8 * cad.math.pi * 0.6 ** 2) < 1e-7
    assert abs(painted_volumes[1] - 0.8 * band_area) < 1e-7
    clipped_paint, _ = run("paintSolid", original, name="Trimmed paint", values=[0, 0, 1, 0.8, 5, 5],
                           brush=paint, trim=[0, 0, 0, 1, 0, 0])
    assert len(clipped_paint["bodies"]) == 1
    assert abs(clipped_paint["bodies"][0]["volume"] - 0.4 * band_area) < 1e-7

    grid = [{"radius": 0.3, "erase": False, "points": [[-3, pos, 5], [3, pos, 5]]}
            for pos in [-3, 0, 3]]
    grid.extend({"radius": 0.3, "erase": False, "points": [[pos, -3, 5], [pos, 3, 5]]}
                for pos in [-3, 0, 3])
    lattice, lattice_folder = run("paintSolid", original, name="Lattice", values=[0, 0, 1, 0.8, 5, 5], brush=grid)
    assert len(lattice["bodies"]) == 1
    grid_solid = cad.validated(cad.read_step(lattice_folder / "0.step"))[0]
    for x in [-1.5, 1.5]:
        for y in [-1.5, 1.5]:
            gauge = cad.BRepPrimAPI_MakeBox(cad.gp_Pnt(x - 0.1, y - 0.1, 4), 0.2, 0.2, 3).Shape()
            intersection = cad.BRepAlgoAPI_Common(grid_solid, gauge)
            assert intersection.IsDone() and cad.volume(intersection.Shape()) < 1e-9

    curved_paint = [{"radius": 0.5, "erase": False, "points": [[2, 0, -2], [2, 0, 2]]}]
    cylinder_paint, curved_folder = run("paintSolid", cutter, name="Curved paint",
                                       values=[1, 0, 0, 0.4, 2, 2], brush=curved_paint)
    assert len(cylinder_paint["bodies"]) == 1
    assert abs(cylinder_paint["bodies"][0]["volume"] - 0.4 * (4 + cad.math.pi * 0.25)) < 1e-7
    assert "CYLINDRICAL_SURFACE" in (curved_folder / "0.step").read_text()

    painted_halves = []
    for start, end in [(-3, 0), (0, 3)]:
        stroke = [{"radius": 0.7, "erase": False, "points": [[start, 0, 5], [end, 0, 5]]}]
        _, paint_folder = run("paintSolid", original, name="Stripe", values=[0, 0, 1, 0.8, 5, 5], brush=stroke)
        painted_halves.append(step(paint_folder, "Stripe"))
    fused, fused_folder = run("fuse", *painted_halves, name="Fused paint")
    assert len(fused["bodies"]) == 1
    assert abs(fused["bodies"][0]["volume"] - 0.8 * (8.4 + cad.math.pi * 0.7 ** 2)) < 1e-7
    assert len(cad.validated(cad.read_step(fused_folder / "0.step"))) == 1

    _, adjoining_folder = run("box", name="Adjoining box", values=[10, 0, 0, 10, 10, 10])
    adjoining, _ = run("fuse", original, step(adjoining_folder, "Adjoining box"), name="Joined cubes")
    assert len(adjoining["bodies"]) == 1
    assert abs(adjoining["bodies"][0]["volume"] - 2000) < 1e-7

    _, detached_folder = run("box", name="Detached box", values=[11, 0, 0, 10, 10, 10])
    try:
        run("fuse", original, step(detached_folder, "Detached box"), name="Separated cubes")
    except cad.CADError as exc:
        assert str(exc) == "fuse_disconnected"
    else:
        raise AssertionError("Unite accepted two separated solids")

    beveled, _ = run("chamfer", original, values=[1, 1])
    assert abs(beveled["bodies"][0]["volume"] - 995) < 1e-7
    _, output = run("export", step(difference_folder, "Bored box"), second)
    exported = cad.validated(cad.read_step(output / "export.step"))
    assert len(exported) == 2
    for action, inputs, parameters, error in [
        ("split", [original], [0, 0, 10, 0, 0, 1], "no_split"),
        ("subtract", [original, original], [], "empty")
    ]:
        try:
            run(action, *inputs, values=parameters)
        except cad.CADError as exc:
            assert str(exc) in (error, "no_solid"), exc
        else:
            raise AssertionError(f"{action} accepted a result it should reject")


if __name__ == "__main__":
    with TemporaryDirectory() as path:
        test_workspace(Path(path))
    print("CAD workspace OCCT regression passed")
