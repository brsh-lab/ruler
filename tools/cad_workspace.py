#!/usr/bin/env python3
"""OCCT operations on STEP solids. Display meshes are derived from the saved STEP."""

import json
import math
import shutil
from pathlib import Path
import sys

from OCP.BRepClass3d import BRepClass3d_SolidClassifier
from OCP.GeomAbs import GeomAbs_Cylinder, GeomAbs_Plane
from OCP.BRepAdaptor import BRepAdaptor_Surface
from OCP.BRepFilletAPI import BRepFilletAPI_MakeFillet
from OCP.Bnd import Bnd_Box
from OCP.BRep import BRep_Builder, BRep_Tool
from OCP.BRepAdaptor import BRepAdaptor_Curve
from OCP.BRepAlgoAPI import BRepAlgoAPI_Common, BRepAlgoAPI_Cut, BRepAlgoAPI_Fuse, BRepAlgoAPI_Section, BRepAlgoAPI_Splitter
from OCP.BRepBndLib import BRepBndLib
from OCP.BRepBuilderAPI import (
    BRepBuilderAPI_MakeEdge, BRepBuilderAPI_MakeFace, BRepBuilderAPI_MakeSolid, BRepBuilderAPI_MakeWire, BRepBuilderAPI_MakeVertex,
    BRepBuilderAPI_Sewing, BRepBuilderAPI_Transform,
)
from OCP.BRepCheck import BRepCheck_Analyzer
from OCP.BRepClass import BRepClass_FaceClassifier
from OCP.BRepFill import BRepFill
from OCP.BRepExtrema import BRepExtrema_DistShapeShape
from OCP.BRepLib import BRepLib
from OCP.BRepFilletAPI import BRepFilletAPI_MakeChamfer
from OCP.BRepGProp import BRepGProp
from OCP.BRepMesh import BRepMesh_IncrementalMesh
from OCP.BRepOffsetAPI import BRepOffsetAPI_ThruSections
from OCP.BRepPrimAPI import BRepPrimAPI_MakeBox, BRepPrimAPI_MakeCylinder, BRepPrimAPI_MakeHalfSpace, BRepPrimAPI_MakePrism
from OCP.GC import GC_MakeArcOfCircle
from OCP.GCPnts import GCPnts_QuasiUniformDeflection
from OCP.GProp import GProp_GProps
from OCP.Geom import Geom_BezierCurve
from OCP.IFSelect import IFSelect_RetDone
from OCP.IntCurvesFace import IntCurvesFace_ShapeIntersector
from OCP.STEPControl import STEPControl_AsIs, STEPControl_Reader, STEPControl_Writer
from OCP.TopAbs import TopAbs_EDGE, TopAbs_FACE, TopAbs_IN, TopAbs_REVERSED, TopAbs_SHELL, TopAbs_SOLID
from OCP.TopExp import TopExp, TopExp_Explorer
from OCP.TopLoc import TopLoc_Location
from OCP.TopoDS import TopoDS, TopoDS_Compound
from OCP.gp import gp_Ax1, gp_Ax2, gp_Circ, gp_Dir, gp_Lin, gp_Pln, gp_Pnt, gp_Trsf, gp_Vec

try:
    from OCP.TopTools import TopTools_IndexedMapOfShape, TopTools_ListOfShape
except ImportError:
    from OCP.OCP.collections import IndexedMap_TopoDS_Shape_TopTools_ShapeMapHasher as TopTools_IndexedMapOfShape
    from OCP.OCP.collections import List_TopoDS_Shape as TopTools_ListOfShape

try:
    from OCP.TColgp import TColgp_Array1OfPnt
except ImportError:
    from OCP.OCP.collections import Array1_gp_Pnt as TColgp_Array1OfPnt

as_solid = getattr(TopoDS, "Solid_s", None) or TopoDS.Solid
as_face = getattr(TopoDS, "Face_s", None) or TopoDS.Face
as_edge = getattr(TopoDS, "Edge_s", None) or TopoDS.Edge
as_shell = getattr(TopoDS, "Shell_s", None) or TopoDS.Shell


class CADError(Exception):
    pass


def require(condition, key):
    if not condition:
        raise CADError(key)


def members(shape, kind, cast):
    explorer = TopExp_Explorer(shape, kind)
    while explorer.More():
        yield cast(explorer.Current())
        explorer.Next()


def solids(shape):
    require(not shape.IsNull(), "empty")
    return list(members(shape, TopAbs_SOLID, as_solid))


def volume(shape):
    properties = GProp_GProps()
    BRepGProp.VolumeProperties_s(shape, properties, 1e-7, True, False)
    return properties.Mass()


def validated(shape):
    bodies = solids(shape)
    require(bodies, "no_solid")
    require(all(BRepCheck_Analyzer(body).IsValid() and volume(body) > 0 for body in bodies), "invalid")
    return bodies


def read_step(path):
    reader = STEPControl_Reader()
    require(reader.ReadFile(str(path)) == IFSelect_RetDone and reader.TransferRoots() > 0, "read")
    return reader.OneShape()


def write_step(shape, path):
    writer = STEPControl_Writer()
    require(writer.Transfer(shape, STEPControl_AsIs) == IFSelect_RetDone, "write")
    require(writer.Write(str(path)) == IFSelect_RetDone, "write")


def bounds(shape):
    box = Bnd_Box()
    BRepBndLib.AddOptimal_s(shape, box, False, False)
    return xyz(box.CornerMin()) + xyz(box.CornerMax())


def xyz(point):
    return [point.X(), point.Y(), point.Z()]


def solid_edges(shape):
    result = TopTools_IndexedMapOfShape()
    TopExp.MapShapes_s(shape, TopAbs_EDGE, result)
    return result


def write_preview(shape, mesh, edge_file, bounds_xyz):
    deflection = min(0.1, max(1e-5, math.dist(bounds_xyz[:3], bounds_xyz[3:]) / 600))
    BRepMesh_IncrementalMesh(shape, deflection, False, 0.35, False)
    index = 0
    triangle_count = 0
    with mesh.open("w", encoding="utf-8") as stream:
        for face in members(shape, TopAbs_FACE, as_face):
            location = TopLoc_Location()
            triangulation = BRep_Tool.Triangulation_s(face, location)
            require(triangulation is not None, "mesh")
            triangle_count += triangulation.NbTriangles()
            require(triangle_count <= 3_000_000, "mesh")
            for vertex in range(1, triangulation.NbNodes() + 1):
                p = xyz(triangulation.Node(vertex).Transformed(location.Transformation()))
                stream.write(f"v {p[0]:.12g} {p[1]:.12g} {p[2]:.12g}\n")
            reversed_face = face.Orientation() == TopAbs_REVERSED
            for triangle in range(1, triangulation.NbTriangles() + 1):
                a, b, c = triangulation.Triangle(triangle).Get()
                if reversed_face:
                    b, c = c, b
                stream.write(f"f {index + a} {index + b} {index + c}\n")
            index += triangulation.NbNodes()
    require(index > 0, "mesh")
    edges = solid_edges(shape)
    # Smooth CAD parts have orders of magnitude fewer selectable edges than faceted fallback bodies.
    if edges.Extent() > 20_000:
        edge_file.write_text("[]", encoding="utf-8")
        return
    with edge_file.open("w", encoding="utf-8") as stream:
        stream.write("[")
        first = True
        for index in range(1, edges.Extent() + 1):
            edge = as_edge(edges.FindKey(index))
            if BRep_Tool.Degenerated_s(edge):
                continue
            try:
                curve = BRepAdaptor_Curve(edge)
                start, end = curve.FirstParameter(), curve.LastParameter()
                sampler = GCPnts_QuasiUniformDeflection(curve, deflection, start, end)
                if sampler.IsDone() and 2 <= sampler.NbPoints() <= 4096:
                    points = [xyz(sampler.Value(point)) for point in range(1, sampler.NbPoints() + 1)]
                else:
                    points = [xyz(curve.Value(start + (end - start) * point / 64)) for point in range(65)]
            except (RuntimeError, ValueError):
                continue
            if not first:
                stream.write(",")
            json.dump({"id": index, "points": points}, stream, separators=(",", ":"), allow_nan=False)
            first = False
        stream.write("]")


def publish(shape, name, directory, index, allow_surface=False, original=None):
    if not allow_surface:
        validated(shape)
    step = directory / f"{index}.step"
    if original is not None:
        # Keep the original STEP precision, metadata and topology on a single-body import.
        shutil.copyfile(original, step)
        saved = shape
    else:
        write_step(shape, step)
        # Edge indices must refer to the topology read back from the saved STEP.
        saved = read_step(step)
    if not allow_surface:
        validated(saved)
    bbox = bounds(saved)
    write_preview(saved, directory / f"{index}.obj", directory / f"{index}.edges.json", bbox)
    return {"name": name, "bounds": bbox, "volume": volume(saved) if solids(saved) else 0.0}


def shape_list(*shapes):
    result = TopTools_ListOfShape()
    for shape in shapes:
        result.Append(shape)
    return result


def subtract(target, cutter):
    before = volume(target)
    operation = BRepAlgoAPI_Cut(target, cutter)
    require(operation.IsDone(), "boolean")
    result = operation.Shape()
    validated(result)
    require(before - volume(result) > max(before * 1e-10, 1e-12), "no_cut")
    return result


def fuse(first, second):
    operation = BRepAlgoAPI_Fuse(first, second)
    require(operation.IsDone(), "fuse")
    operation.SimplifyResult(True, True)
    parts = validated(operation.Shape())
    require(len(parts) == 1, "fuse_disconnected")
    return parts[0]


def cylinder_reference(shape):
    """Recognize a full, capped analytic cylinder regardless of STEP face splits."""
    require(len(validated(shape)) == 1, "guide_cylinder")
    surfaces = [BRepAdaptor_Surface(f) for f in members(shape, TopAbs_FACE, as_face)]
    sides = [s.Cylinder() for s in surfaces if s.GetType() == GeomAbs_Cylinder]
    require(sides, "guide_cylinder")
    reference = sides[0]
    axis = reference.Axis().Direction()
    line = gp_Lin(reference.Axis())
    radius = reference.Radius()
    caps = []
    for surface in surfaces:
        if surface.GetType() == GeomAbs_Plane:
            plane = surface.Plane()
            require(plane.Axis().Direction().IsParallel(axis, 1e-7), "guide_cylinder")
            caps.append(gp_Vec(reference.Location(), plane.Location()).Dot(gp_Vec(axis)))
        else:
            require(surface.GetType() == GeomAbs_Cylinder, "guide_cylinder")
            side = surface.Cylinder()
            require(side.Axis().Direction().IsParallel(axis, 1e-7)
                    and line.Distance(side.Location()) < 1e-6
                    and abs(side.Radius() - radius) < 1e-6, "guide_cylinder")
    require(len(caps) >= 2, "guide_cylinder")
    length = max(caps) - min(caps)
    require(length > 1e-5 and math.isclose(volume(shape), math.pi * radius ** 2 * length,
                                         rel_tol=1e-6), "guide_cylinder")
    return reference.Location().Translated(gp_Vec(axis).Multiplied((min(caps)+max(caps))/2)), axis, radius


def round_junction(body, origin, axis, outer, end, fillet):
    # Only the lower boundary of the new lateral face. Skip the cap and periodic seam.
    line = gp_Lin(origin, axis)
    builder = BRepFilletAPI_MakeFillet(body)
    for face in members(body, TopAbs_FACE, as_face):
        surface = BRepAdaptor_Surface(face)
        if surface.GetType() != GeomAbs_Cylinder:
            continue
        side = surface.Cylinder()
        if (abs(side.Radius() - outer) > 1e-6 or line.Distance(side.Location()) > 1e-6
                or not side.Axis().Direction().IsParallel(axis, 1e-7)):
            continue
        for edge in members(face, TopAbs_EDGE, as_edge):
            if BRep_Tool.IsClosed_s(edge, face):
                continue
            curve = BRepAdaptor_Curve(edge)
            p = curve.Value((curve.FirstParameter() + curve.LastParameter()) / 2)
            if gp_Vec(origin, p).Dot(gp_Vec(axis)) < end - 1e-5 and builder.Contour(edge) == 0:
                builder.Add(fillet, edge)
    require(builder.NbContours() > 0, "guide_fillet")
    builder.Build()
    require(builder.IsDone(), "guide_fillet")
    shape = builder.Shape()
    require(len(validated(shape)) == 1 and volume(shape) > volume(body), "guide_fillet")
    return shape


def guide_sleeve(shapes, values, preview_radii=None, adaptive=False, anatomy=None):
    planned = len(shapes) == 1 and len(values) == 12
    require(planned or (len(shapes) == 2 and len(values) == 5), "dimensions")
    guide = shapes[0]
    require(len(validated(guide)) == 1, "sleeve_join")
    diameter, bore, height, fillet, reverse = values[:5]
    if planned:
        origin = gp_Pnt(*values[5:8])
        outward = gp_Vec(gp_Pnt(*values[8:11]), origin)
        require(outward.Magnitude() > 1e-5 and values[11] > 1e-5, "dimensions")
        axis, screw_radius = gp_Dir(outward), values[11] / 2
    else:
        origin, axis, screw_radius = cylinder_reference(shapes[1])
    outer, inner = diameter / 2, bore / 2 if bore else screw_radius
    require(outer > inner > 1e-5 and height > 0 and fillet >= 0, "dimensions")
    box = bounds(guide)
    span = max(math.dist(xyz(origin), corner) for corner in (box[:3], box[3:])) + math.dist(box[:3], box[3:]) + 1

    def hits(body, direction, limit):
        test = IntCurvesFace_ShapeIntersector()
        test.Load(body, 1e-7)
        test.Perform(gp_Lin(origin, direction), -limit, limit)
        require(test.IsDone(), "sleeve_axis")
        points = []
        for t in sorted(test.WParameter(i+1) for i in range(test.NbPnt())):
            if not points or t - points[-1] > 1e-6:
                points.append(t)
        return points

    distances = hits(guide, axis, span)
    require(len(distances) == 2, "guide_crossing")
    low, high = distances
    # Default to the side away from the screw midpoint. A cylinder has no intrinsic tip.
    if (not planned and high + low < 0) != bool(reverse):
        axis = axis.Reversed()
        low, high = -high, -low
    thickness = high - low
    require(height > thickness + 1e-5, "guide_height")
    end = low + height
    def point(t):
        return origin.Translated(gp_Vec(axis).Multiplied(t))
    def tube(r, a, b):
        return BRepPrimAPI_MakeCylinder(gp_Ax2(point(a), axis), r, b-a).Shape()

    # Keep only the exterior piece. An inclined sleeve must not protrude under the guide.
    pieces = solids(subtract(tube(outer, -span, end), guide))
    require(len(pieces) == 2, "guide_footprint")
    probe = point(end - min(0.001, (end-high)/2))
    outside = [s for s in pieces if BRepClass3d_SolidClassifier(s, probe, 1e-7).State() == TopAbs_IN]
    require(len(outside) == 1, "guide_footprint")
    cap = tube(outer, end - min(0.001, (end-high)/2), end)
    require(volume(BRepAlgoAPI_Common(cap, guide).Shape()) < 1e-9, "guide_height")
    joined = fuse(guide, outside[0])
    cutter = tube(inner, -span, end + span)
    def finish(radius):
        rounded = round_junction(joined, origin, axis, outer, end, radius) if radius else joined
        result = subtract(rounded, cutter)
        require(len(validated(result)) == 1 and not hits(result, axis, end + 2*span), "sleeve_bore")
        if anatomy is not None:
            check = BRepAlgoAPI_Common(result, anatomy)
            require(check.IsDone() and abs(volume(check.Shape())) < 1e-6, "paint_collision")
        return result

    if adaptive:
        # Keep the best complete bored solid. A larger fillet may build yet break
        # the bore, expose the inner face or collide with the source bone.
        result = finish(0)
        low_r, high_r = 0., min(outer, (height - thickness) * .95)
        trial = high_r
        for _ in range(10):
            if trial < .025 or high_r - low_r < .04:
                break
            try:
                candidate = finish(trial)
            except (RuntimeError, CADError, ValueError):
                high_r = trial
            else:
                low_r, result = trial, candidate
            trial = (low_r + high_r) * .5
        if preview_radii is not None:
            preview_radii.append(low_r)
    else:
        for scale in ((1., .5, .2, 0.) if preview_radii is not None else (1.,)):
            try:
                result = finish(fillet * scale)
            except (RuntimeError, CADError, ValueError):
                if not fillet or scale == 0:
                    raise
                if preview_radii is None:
                    raise CADError("guide_fillet")
                continue
            if preview_radii is not None:
                preview_radii.append(fillet * scale)
            break
    return result, [thickness, height - thickness, inner*2] + xyz(point(low)) + xyz(point(end))


def sleeve_along_axis(shapes, values):
    require(len(shapes) <= 2 and len(values) == 11 and all(map(math.isfinite, values)), "dimensions")
    entry = gp_Pnt(*values[:3])
    outward = gp_Vec(gp_Pnt(*values[3:6]), entry)
    require(outward.Magnitude() > 1e-5, "dimensions")
    axis = gp_Dir(outward)
    bore_diameter, wall, height, offset, overlap = values[6:]
    require(min(bore_diameter, wall, height) > 1e-5 and (not shapes or overlap > 1e-5), "dimensions")
    bore_radius = bore_diameter / 2
    margin = max(0.01, bore_radius * 0.01)
    line = gp_Lin(entry, axis)
    tolerance = 1e-7

    def cylinder(radius, start, end):
        origin = entry.Translated(gp_Vec(axis).Multiplied(start))
        return BRepPrimAPI_MakeCylinder(gp_Ax2(origin, axis), radius, end - start).Shape()

    def extents(shape):
        bbox = bounds(shape)
        intervals = zip(xyz(entry), xyz(axis), zip(bbox[:3], bbox[3:]))
        projected = [sorted(((a - p) * d, (b - p) * d)) for p, d, (a, b) in intervals]
        return sum(pair[0] for pair in projected), sum(pair[1] for pair in projected)

    def intersections(shape, low, high):
        intersector = IntCurvesFace_ShapeIntersector()
        intersector.Load(shape, tolerance)
        intersector.Perform(line, low, high)
        require(intersector.IsDone(), "sleeve_axis")
        return [intersector.WParameter(index) for index in range(1, intersector.NbPnt() + 1)]

    anchor = 0.0
    if shapes:
        base = shapes[0]
        require(len(validated(base)) == 1, "sleeve_join")
        low, high = extents(base)
        hits = intersections(base, low - margin, high + margin)
        require(len(hits) >= 2 and max(hits) - min(hits) > tolerance, "sleeve_axis")
        anchor = max(hits)
    start, end = anchor + offset - (overlap if shapes else 0), anchor + offset + height
    solid = cylinder(bore_radius + wall, start, end)

    if len(shapes) == 2:
        relief = BRepAlgoAPI_Cut(solid, shapes[1])
        require(relief.IsDone(), "sleeve_trim")
        pieces = solids(relief.Shape())
        require(len(pieces) == 1, "sleeve_trim")
        solid = validated(pieces[0])[0]
    if shapes:
        require(volume(solid) > tolerance, "sleeve_join")
        original_volume = volume(base)
        solid = fuse(base, solid)
        require(volume(solid) > original_volume + max(original_volume * 1e-10, 1e-12), "sleeve_join")

    low, high = extents(solid)
    result = subtract(solid, cylinder(bore_radius, low - margin, high + margin))
    require(len(validated(result)) == 1 and not intersections(result, low - margin, high + margin), "sleeve_bore")
    return result


def split(body, center, direction):
    bbox = bounds(body)
    # Anchor the finite tool near the actual body, even when a distant reference plane is used.
    midpoint = [(a + b) / 2 for a, b in zip(bbox[:3], bbox[3:])]
    normal = gp_Dir(*direction)
    axis = [normal.X(), normal.Y(), normal.Z()]
    separation = sum(n * (m - c) for n, m, c in zip(axis, midpoint, center))
    plane_point = [m - separation * n for m, n in zip(midpoint, axis)]
    radius = math.dist(bbox[:3], bbox[3:]) * 2
    require(abs(separation) < radius, "no_split")
    face = BRepBuilderAPI_MakeFace(gp_Pln(gp_Pnt(*plane_point), normal), -radius, radius, -radius, radius).Face()
    pieces = split_by_tool(body, face)

    def position(piece):
        lo_x, lo_y, lo_z, hi_x, hi_y, hi_z = bounds(piece)
        return sum(n * coordinate for n, coordinate in zip(axis, (lo_x + hi_x, lo_y + hi_y, lo_z + hi_z)))

    return sorted(pieces, key=position)


def split_by_tool(body, *tools):
    operation = BRepAlgoAPI_Splitter()
    operation.SetArguments(shape_list(body))
    operation.SetTools(shape_list(*tools))
    operation.Build()
    require(operation.IsDone(), "split")
    pieces = validated(operation.Shape())
    require(len(pieces) > len(solids(body)), "no_split")
    before = volume(body)
    require(abs(before - sum(volume(piece) for piece in pieces)) <= max(before * 1e-6, 1e-10), "split")
    return pieces

def chamfer(body, edge_id, distance):
    edges = solid_edges(body)
    require(1 <= edge_id <= edges.Extent() and distance > 0, "chamfer")
    tool = BRepFilletAPI_MakeChamfer(body)
    tool.Add(distance, as_edge(edges.FindKey(edge_id)))
    require(tool.NbContours() > 0, "chamfer")
    tool.Build()
    require(tool.IsDone(), "chamfer")
    return tool.Shape()


def make_profile_edge(segment, offset):
    require(len(segment) in (2, 4) and all(len(point) == 3 and all(map(math.isfinite, point))
                                          for point in segment), "profile")
    points = [gp_Pnt(*point).Translated(offset) for point in segment]
    if len(points) == 2:
        builder = BRepBuilderAPI_MakeEdge(*points)
    else:
        poles = TColgp_Array1OfPnt(1, 4)
        for index, point in enumerate(points, 1):
            poles.SetValue(index, point)
        builder = BRepBuilderAPI_MakeEdge(Geom_BezierCurve(poles))
    require(builder.IsDone(), "profile")
    return builder.Edge()


def profile_wire(segments, offset):
    require(3 <= len(segments) <= 256, "profile")
    wire = BRepBuilderAPI_MakeWire()
    for segment in segments:
        wire.Add(make_profile_edge(segment, offset))
        require(wire.IsDone(), "profile")
    profile = wire.Wire()
    require(profile.Closed(), "profile")
    return profile


def knife_pieces(body, segments, depth, straight):
    require(1 <= len(segments) <= 127 and len(depth) == 3, "knife_path")
    require(all(len(segment) in (2, 4) and
                all(len(point) == 3 and all(map(math.isfinite, point)) for point in segment)
                for segment in segments), "knife_path")
    axis = gp_Dir(*depth)
    start = gp_Pnt(*segments[0][0])
    if straight:
        require(len(segments) == 1 and len(segments[0]) == 2, "knife_path")
        line = gp_Vec(start, gp_Pnt(*segments[0][1]))
        normal = gp_Vec(axis).Crossed(line)
        require(normal.Magnitude() > 1e-7, "knife_path")
        direction = [normal.X(), normal.Y(), normal.Z()]
        return split(body, xyz(start), direction)

    # Sweep the open stroke past both depth limits of the body.
    bbox = bounds(body)
    center = [(lo + hi) * 0.5 for lo, hi in zip(bbox[:3], bbox[3:])]
    vector = [axis.X(), axis.Y(), axis.Z()]
    half_depth = sum(abs(n) * (hi - lo) * 0.5 for n, lo, hi in zip(vector, bbox[:3], bbox[3:]))
    margin = max(1e-3, math.dist(bbox[:3], bbox[3:]) * 0.025)
    offset = sum(n * (c - a) for n, c, a in zip(vector, center, xyz(start)))
    offset -= half_depth + margin
    translation = gp_Vec(axis).Multiplied(offset)
    wire = BRepBuilderAPI_MakeWire()
    for segment in segments:
        wire.Add(make_profile_edge(segment, translation))
        require(wire.IsDone(), "knife_path")
    require(not wire.Wire().Closed(), "knife_path")
    sweep = BRepPrimAPI_MakePrism(wire.Wire(), gp_Vec(axis).Multiplied(2 * (half_depth + margin)), True, True)
    require(sweep.IsDone(), "knife_path")
    return sorted(split_by_tool(body, sweep.Shape()), key=bounds)


def extrude(segments, direction, depth, symmetric, start_offset=0):
    require(abs(depth) > 1e-7, "profile")
    normal = gp_Dir(*direction)
    travel = gp_Vec(normal.X() * depth, normal.Y() * depth, normal.Z() * depth)
    offset = start_offset - (depth * 0.5 if symmetric else 0)
    profile = profile_wire(segments, gp_Vec(normal).Multiplied(offset))
    face = BRepBuilderAPI_MakeFace(profile, True)
    require(face.IsDone() and BRepCheck_Analyzer(face.Face()).IsValid(), "profile")
    prism = BRepPrimAPI_MakePrism(face.Face(), travel, True, True)
    require(prism.IsDone(), "extrude")
    return prism.Shape()


def combine_sketches(outlines, values):
    require(2 <= len(outlines) <= 8 and len(values) == 2 + 3 * len(outlines), "profile")
    depth, keep_common = values[:2]
    require(keep_common in (0, 1), "dimensions")
    body = extrude(outlines[0], values[2:5], depth, False)
    low_x, low_y, low_z, high_x, high_y, high_z = bounds(body)
    intervals = list(zip((low_x, low_y, low_z), (high_x, high_y, high_z)))
    margin = max(0.01, math.dist((low_x, low_y, low_z), (high_x, high_y, high_z)) * 0.01)
    tools = []
    for index, outline in enumerate(outlines[1:], start=1):
        require(len(outline) >= 3 and len(outline[0]) in (2, 4) and len(outline[0][0]) == 3, "profile")
        direction = gp_Dir(*values[2 + 3 * index:5 + 3 * index])
        axis = xyz(direction)
        low = sum(min(n * a, n * b) for n, (a, b) in zip(axis, intervals))
        high = sum(max(n * a, n * b) for n, (a, b) in zip(axis, intervals))
        base = sum(n * a for n, a in zip(axis, outline[0][0]))
        tools.append(extrude(outline, axis, high - low + 2 * margin, False, low - base - margin))
    if not keep_common:
        return sorted(split_by_tool(body, *tools), key=bounds)
    for tool in tools:
        common = BRepAlgoAPI_Common(body, tool)
        require(common.IsDone() and solids(common.Shape()), "sketch_overlap")
        body = common.Shape()
    return sorted(validated(body), key=bounds)


def section_solid(body, values):
    require(len(values) == 7 and abs(values[6]) > 1e-6, "dimensions")
    normal = gp_Dir(*values[3:6])
    plane = BRepBuilderAPI_MakeFace(gp_Pln(gp_Pnt(*values[:3]), normal)).Face()
    operation = BRepAlgoAPI_Common(body, plane)
    require(operation.IsDone() and not operation.Shape().IsNull(), "section_face")
    faces = list(members(operation.Shape(), TopAbs_FACE, as_face))
    require(faces, "section_face")
    travel = gp_Vec(normal).Multiplied(values[6])
    result = []
    for face in faces:
        prism = BRepPrimAPI_MakePrism(face, travel, True, True)
        require(prism.IsDone(), "section_face")
        result.extend(validated(prism.Shape()))
    return sorted(result, key=bounds)


def section_paths(body, values):
    require(len(values) == 6, "cut_section")
    plane = BRepBuilderAPI_MakeFace(gp_Pln(gp_Pnt(*values[:3]), gp_Dir(*values[3:]))).Face()
    section = BRepAlgoAPI_Section(body, plane, True)
    require(section.IsDone(), "cut_section")
    paths = []
    for edge in members(section.Shape(), TopAbs_EDGE, as_edge):
        if BRep_Tool.Degenerated_s(edge):
            continue
        curve = BRepAdaptor_Curve(edge)
        start, end = curve.FirstParameter(), curve.LastParameter()
        sampler = GCPnts_QuasiUniformDeflection(curve, 0.001, start, end)
        if sampler.IsDone() and 2 <= sampler.NbPoints() <= 8192:
            path = [xyz(sampler.Value(i)) for i in range(1, sampler.NbPoints() + 1)]
        else:
            path = [xyz(curve.Value(start + (end - start) * i / 256)) for i in range(257)]
        paths.append(path)
    require(paths, "cut_section")
    return paths


def cut_guide(body, outlines, values):
    require(len(outlines) == 2 and len(values) == 14, "guide_outline")
    front = extrude(outlines[0], values[:3], values[3], False)
    side = extrude(outlines[1], values[4:7], values[7], False)
    overlap = BRepAlgoAPI_Common(front, side)
    require(overlap.IsDone() and len(validated(overlap.Shape())) == 1, "guide_outline")
    blank = overlap.Shape()

    origin = gp_Pnt(*values[8:11])
    normal = gp_Dir(*values[11:14])
    plane = BRepBuilderAPI_MakeFace(gp_Pln(origin, normal)).Face()
    retained = origin.Translated(gp_Vec(normal))
    half = BRepPrimAPI_MakeHalfSpace(plane, retained)
    clip = BRepAlgoAPI_Common(blank, half.Solid())
    require(clip.IsDone() and len(validated(clip.Shape())) == 1, "guide_outline")
    blank = clip.Shape()

    result = subtract(blank, body)
    require(len(validated(result)) == 1, "guide_disconnected")
    section = BRepAlgoAPI_Section(result, plane, True)
    require(section.IsDone() and any(members(section.Shape(), TopAbs_EDGE, as_edge)), "guide_edge")
    return result


def follow_faces(operation, faces):
    """Propagate only the exterior skin through a Boolean operation."""
    result = []
    for face in faces:
        if operation.IsDeleted(face):
            continue
        changed = list(operation.Modified(face))
        result.extend([as_face(f) for f in changed] if changed else [face])
    return result


def round_upper_rim(solid, skin, thickness, limit=0.8, applied=None, adaptive=False, protected=None):
    # A shared edge inside the skin is a patch seam, not part of its perimeter.
    surfaces = TopTools_IndexedMapOfShape()
    for face in skin:
        surfaces.Add(face)
    edges = solid_edges(solid)
    counts = {}
    for face in members(solid, TopAbs_FACE, as_face):
        if not surfaces.Contains(face):
            continue
        for edge in members(face, TopAbs_EDGE, as_edge):
            if not BRep_Tool.Degenerated_s(edge):
                key = edges.FindIndex(edge)
                counts[key] = counts.get(key, 0) + 1
    rim = [as_edge(edges.FindKey(i)) for i, count in counts.items() if count == 1]
    require(rim, "upper_fillet")
    before = volume(solid)
    require(math.isfinite(limit) and limit > 0, "dimensions")
    # Cap absolute size on thick pads. Tight bends can be much smaller than the thickness.
    target = min(thickness * (.76 if adaptive else .4), limit)
    def area(faces):
        result = 0.
        for face in faces:
            props = GProp_GProps()
            BRepGProp.SurfaceProperties_s(face, props)
            result += props.Mass()
        return result
    imprint = area(protected) if protected else 0.
    for factor in (1, 0.65, 0.35, 0.16, 0.075, 0.035):
        radius = target * factor
        if radius < min(target, 0.005):
            break
        try:
            fillet = BRepFilletAPI_MakeFillet(solid)
            for edge in rim:
                if not fillet.Contour(edge):
                    fillet.Add(radius, edge)
            if not all(fillet.Contour(edge) for edge in rim):
                continue
            fillet.Build()
            if fillet.IsDone():
                parts = validated(fillet.Shape())
                if len(parts) == 1 and volume(parts[0]) < before:
                    if imprint and area(follow_faces(fillet, protected)) < imprint - max(1e-5, imprint * 1e-6):
                        continue
                    if applied is not None:
                        applied.append(radius)
                    return parts[0]
        except Exception:
            continue
    raise CADError("upper_fillet")


def surface_arch(body, samples, values, skin=None):
    require(len(values) == 2 and min(values) > 1e-6, "dimensions")
    require(3 <= len(samples) <= 24 and all(
        len(sample) == 2 and all(len(vector) == 3 and all(map(math.isfinite, vector)) for vector in sample)
        for sample in samples), "arch_points")
    width, thickness = values
    points = [gp_Pnt(*position) for position, _ in samples]
    require(all(a.Distance(b) > 1e-5 for i, a in enumerate(points) for b in points[i + 1:]), "arch_points")
    steps = [gp_Vec(a, b).Normalized() for a, b in zip(points, points[1:])]
    loft = BRepOffsetAPI_ThruSections(True, False, 1e-7)
    loft.CheckCompatibility(False)
    loft.SetMaxDegree(3)
    previous_lateral = None
    for i, (point, (_, normal)) in enumerate(zip(points, samples)):
        tangent = steps[0] if i == 0 else steps[-1] if i == len(points) - 1 else steps[i - 1].Added(steps[i])
        outward = gp_Vec(*normal)
        require(tangent.Magnitude() > 1e-7 and outward.Magnitude() > 1e-7, "arch_points")
        tangent = tangent.Normalized()
        lateral = outward.Crossed(tangent)
        require(lateral.Magnitude() > 1e-6 * outward.Magnitude(), "arch_points")
        lateral = lateral.Normalized()
        require(previous_lateral is None or previous_lateral.Dot(lateral) > 0, "arch_points")
        previous_lateral = lateral
        outward = tangent.Crossed(lateral)
        half_width = lateral.Multiplied(width / 2)
        inner = point.Translated(outward.Multiplied(-min(0.5, thickness / 2)))
        outer = point.Translated(outward.Multiplied(thickness))
        corners = [xyz(p) for p in (inner.Translated(half_width.Reversed()), inner.Translated(half_width),
                                    outer.Translated(half_width), outer.Translated(half_width.Reversed()))]
        wire = profile_wire(list(zip(corners, corners[1:] + corners[:1])), gp_Vec())
        if i == 0:
            outer_edge = list(members(wire, TopAbs_EDGE, as_edge))[2]
        loft.AddWire(wire)
    loft.Build()
    require(loft.IsDone() and len(validated(loft.Shape())) == 1, "surfaceArch")
    # Trim overlap using the actual STEP body. Tangential contact can leave the blank unchanged.
    cut = BRepAlgoAPI_Cut(loft.Shape(), body)
    require(cut.IsDone() and not cut.Shape().IsNull(), "surfaceArch")
    require(len(solids(cut.Shape())) == 1, "arch_fit")
    if skin is not None:
        skin.extend(follow_faces(cut, [as_face(loft.GeneratedFace(outer_edge))]))
    return validated(cut.Shape())[0]


# The viewport displays an OCCT tessellation with deflection <= 0.1 mm.
# At folds and at the edge of a footprint a ray can miss even when the
# chosen triangle is adjacent to a real contact face. Check distance too.
CONTACT_TOLERANCE = .20


def hit_on_contact(probe, imprint, position, normal, tolerance=CONTACT_TOLERANCE):
    point = gp_Pnt(*position)
    probe.Perform(gp_Lin(point, gp_Dir(*normal)), -tolerance, tolerance)
    if probe.IsDone() and probe.NbPnt():
        return True
    vertex = BRepBuilderAPI_MakeVertex(point).Vertex()
    distance = BRepExtrema_DistShapeShape(vertex, imprint)
    return distance.IsDone() and distance.Value() <= tolerance


def check_outline_hits(faces, samples, direction):
    if not samples or faces is None:
        return
    require(faces, "outline_contact")
    imprint = assembly(faces)
    probe = IntCurvesFace_ShapeIntersector()
    probe.Load(imprint, 1e-5)
    for position, normal in samples:
        require(hit_on_contact(probe, imprint, position, normal), "outline_contact")


def surface_patch(body, outline, values, skin=None, contact_faces=None):
    require(len(values) == 6 and values[3] > 1e-6, "dimensions")
    direction = gp_Dir(*values[:3])
    unit = gp_Vec(direction)
    thickness, base_depth, sampled_low = values[3:]
    edges = [point for segment in outline for point in segment]
    require(edges and all(len(point) == 3 and all(map(math.isfinite, point)) for point in edges), "profile")
    require(all(abs(unit.Dot(gp_Vec(*point)) - base_depth) < 1e-5 for point in edges), "profile")
    profile = BRepBuilderAPI_MakeFace(profile_wire(outline, gp_Vec()), True)
    require(profile.IsDone() and BRepCheck_Analyzer(profile.Face()).IsValid(), "profile")
    result = fit_surface_mask(body, profile.Face(), unit, thickness, base_depth, sampled_low, single=True, skin=skin, contact_faces=contact_faces)
    return validated(result)[0]


def translate(shape, shift):
    transform = gp_Trsf()
    transform.SetTranslation(shift)
    return BRepBuilderAPI_Transform(shape, transform, True).Shape()


def fit_surface_mask(body, mask, unit, thickness, base_depth, sampled_low, single=False, skin=None, contact_faces=None):
    box = bounds(body)
    high = sum(max(axis * low, axis * high) for axis, low, high in zip(xyz(unit), box[:3], box[3:]))
    margin = max(0.002, thickness * 0.01)
    low = sampled_low - thickness - margin
    require(high > low, "patch_fit")
    profile = translate(mask, unit.Multiplied(low - base_depth))
    column = BRepPrimAPI_MakePrism(profile, unit.Multiplied(high - low + margin), True, True)
    require(column.IsDone(), "patch_fit")
    common = BRepAlgoAPI_Common(body, column.Shape())
    require(common.IsDone(), "patch_fit")
    clipped = common.Shape()
    parts = validated(clipped)
    require(not single or len(parts) == 1, "patch_fit")
    shift = gp_Trsf()
    shift.SetTranslation(unit.Multiplied(thickness))
    movement = BRepBuilderAPI_Transform(clipped, shift, True)
    shifted = movement.Shape()
    overlap = BRepAlgoAPI_Common(shifted, clipped)
    require(overlap.IsDone() and solids(overlap.Shape()), "patch_fit")
    formed = BRepAlgoAPI_Cut(shifted, body)
    require(formed.IsDone(), "patch_fit")
    parts = validated(formed.Shape())
    require(not single or len(parts) == 1, "patch_fit")
    if contact_faces is not None:
        # Only count actual imprint faces, never unchanged source faces outside this pad.
        present = TopTools_IndexedMapOfShape()
        for f in members(formed.Shape(), TopAbs_FACE, as_face):
            present.Add(f)
        contact_faces.extend(f for f in follow_faces(formed, members(body, TopAbs_FACE, as_face)) if present.Contains(f))
        require(contact_faces, "paint_contact")
    if skin is not None:
        # Only translated source faces are the top. The prism walls and the
        # new faces produced by subtracting the original body are excluded.
        clipped_faces = follow_faces(common, members(body, TopAbs_FACE, as_face))
        upper = [as_face(movement.ModifiedShape(face)) for face in clipped_faces]
        skin.extend(follow_faces(formed, upper))
    return formed.Shape()


def brush_face(a, b, direction, radius):
    tangent = gp_Vec(a, b)
    if tangent.Magnitude() < 1e-7:
        circle = gp_Circ(gp_Ax2(a, direction), radius)
        edge = BRepBuilderAPI_MakeEdge(circle).Edge()
        wire = BRepBuilderAPI_MakeWire(edge).Wire()
    else:
        forward = tangent.Normalized().Multiplied(radius)
        side = gp_Vec(direction).Crossed(forward)
        left_a, left_b = a.Translated(side), b.Translated(side)
        right_a, right_b = a.Translated(side.Reversed()), b.Translated(side.Reversed())
        builder = BRepBuilderAPI_MakeWire()
        builder.Add(BRepBuilderAPI_MakeEdge(left_a, left_b).Edge())
        builder.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(left_b, b.Translated(forward), right_b).Value()).Edge())
        builder.Add(BRepBuilderAPI_MakeEdge(right_b, right_a).Edge())
        builder.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(right_a, a.Translated(forward.Reversed()), left_a).Value()).Edge())
        require(builder.IsDone(), "paint_fit")
        wire = builder.Wire()
    profile = BRepBuilderAPI_MakeFace(wire, True)
    require(profile.IsDone(), "paint_fit")
    return profile.Face()


def paint_mask(strokes, direction, base_depth):
    require(strokes and sum(len(stroke["points"]) for stroke in strokes) <= 1024, "paint_fit")
    unit = gp_Vec(direction)
    mask = None
    batch = []
    erasing = False

    def apply(mask, batch, erasing):
        if not batch:
            return mask
        if erasing:
            if mask is None:
                return None
            operation = BRepAlgoAPI_Cut()
            arguments, tools = [mask], batch
        else:
            arguments = [mask] + batch if mask is not None else batch
            if len(arguments) == 1:
                return arguments[0]
            operation = BRepAlgoAPI_Fuse()
            arguments, tools = arguments[:1], arguments[1:]
        operation.SetArguments(shape_list(*arguments))
        operation.SetTools(shape_list(*tools))
        operation.Build()
        require(operation.IsDone(), "paint_fit")
        operation.SimplifyResult(True, True)
        result = operation.Shape()
        return result if not result.IsNull() and any(members(result, TopAbs_FACE, as_face)) else None

    for stroke in strokes:
        radius = stroke["radius"]
        points = stroke["points"]
        require(math.isfinite(radius) and radius >= 0.05 and points, "paint_fit")
        if stroke["erase"] != erasing:
            mask = apply(mask, batch, erasing)
            batch = []
            erasing = stroke["erase"]
        require(all(len(point) == 3 and all(map(math.isfinite, point)) and
                    abs(unit.Dot(gp_Vec(*point)) - base_depth) < 1e-5 for point in points), "paint_fit")
        points = [gp_Pnt(*point) for point in points]
        pairs = zip(points, points[1:]) if len(points) > 1 else [(points[0], points[0])]
        batch.extend(brush_face(a, b, direction, radius) for a, b in pairs)
    mask = apply(mask, batch, erasing)
    require(mask is not None, "paint_empty")
    return mask


def erased_hit(point, normal, stroke):
    # A stroke erases a swept disk between consecutive hits, not just its endpoints.
    points = stroke["points"]
    for i, start in enumerate(points):
        if gp_Dir(*normal).Dot(gp_Dir(*stroke["normals"][i])) <= .4:
            continue
        end = points[min(i+1, len(points)-1)]
        line = gp_Vec(gp_Pnt(*start), gp_Pnt(*end))
        delta = gp_Vec(gp_Pnt(*start), gp_Pnt(*point))
        fraction = max(0., min(1., delta.Dot(line)/max(1e-12,line.SquareMagnitude())))
        if delta.Subtracted(line.Multiplied(fraction)).Magnitude() <= stroke["radius"] + .15:
            return True
    return False


def local_paint(body, strokes, thickness, trim, rounding, limit, radii, contact, adaptive=False):
    # Snap viewport hits back to the exact STEP surface before forming a
    # pad. Even a 0.1 mm tessellation error can swallow a thin extrusion.
    require(strokes and 0 < sum(len(s["points"]) for s in strokes) <= 1024, "paint_fit")
    probe = IntCurvesFace_ShapeIntersector()
    probe.Load(body, 1e-5)
    corrected = []
    for stroke in strokes:
        normals = stroke.get("normals", [])
        require(len(normals) == len(stroke["points"]), "paint_fit")
        points = []
        for p, n in zip(stroke["points"], normals):
            require(len(p) == len(n) == 3 and all(map(math.isfinite, p + n)) and math.hypot(*n) > 1e-7, "paint_fit")
            probe.Perform(gp_Lin(gp_Pnt(*p), gp_Dir(*n)), -CONTACT_TOLERANCE, CONTACT_TOLERANCE)
            if probe.IsDone() and probe.NbPnt():
                k = min(range(1, probe.NbPnt() + 1), key=lambda k: abs(probe.WParameter(k)))
                points.append(list(xyz(probe.Pnt(k))))
            else:
                points.append(p)
        corrected.append(dict(stroke, points=points))
    strokes = corrected
    # First try the requested footprint. If a local tangent pad misses a
    # concavity, extend its inward reach without growing the brush radius.
    # Retry a clean, unrounded blank before changing the local construction.
    attempts = [(1., 1.), (.55, 1.), (0., 1.)] if rounding else [(0., 1.)]
    attempts += [(1. if rounding else 0., 2.), (0., 2.), (0., 3.)]
    seen = set()
    for scale, penetration in attempts:
        if (scale, penetration) in seen:
            continue
        seen.add((scale, penetration))
        attempt_radii, areas = [], []
        try:
            parts = _local_paint(body, strokes, thickness, trim, scale > 0,
                                 min(thickness * (.76 if adaptive else .4), limit) * scale if scale else limit,
                                 attempt_radii, areas, adaptive, penetration)
        except (CADError, RuntimeError) as error:
            if isinstance(error, CADError) and str(error) not in (
                    "paint_fit", "paint_contact", "invalid", "no_solid", "empty"):
                raise
            last_error = error
            continue
        radii.extend(attempt_radii if scale else ([0.] if rounding else []))
        contact.extend(areas)
        return parts
    raise CADError("paint_contact") from last_error


def _local_paint(body, strokes, thickness, trim, rounding, limit, radii, contact, adaptive=False, penetration=1.):
    """Form overlapping local pads, round their free edges, then cut the exact STEP imprint."""
    require(strokes and 0 < sum(len(s["points"]) for s in strokes) <= 1024, "paint_fit")
    require(thickness > 1e-6 and math.isfinite(limit) and limit > 0, "dimensions")
    groups = []
    unique = []
    for stroke in strokes:
        if not unique or stroke != unique[-1]:
            unique.append(stroke)
    strokes = unique
    for order, stroke in enumerate(strokes):
        radius, points, normals = stroke["radius"], stroke["points"], stroke.get("normals", [])
        require(math.isfinite(radius) and radius >= .05 and points and len(points) == len(normals), "paint_fit")
        for p, n in zip(points, normals):
            require(len(p) == len(n) == 3 and all(map(math.isfinite, p + n)) and math.hypot(*n) > 1e-7, "paint_fit")
        if stroke["erase"]:
            continue
        for p, n in zip(points, normals):
            axis = gp_Vec(*n).Normalized()
            point = gp_Pnt(*p)
            # Do not let a fold or the opposite cortex share a projection.
            match = None
            for group in reversed(groups):
                center, normal, samples = group
                delta = gp_Vec(center, point)
                if (normal.Dot(axis) >= .9 and abs(delta.Dot(normal)) <= min(thickness * .35, radius * .4)
                        and delta.Magnitude() <= 4 * radius):
                    match = group
                    break
            if match is None:
                match = (point, axis, [])
                groups.append(match)
            match[2].append((order, point, axis))
    require(groups, "paint_fit")
    blanks = []
    for center, _, samples in groups:
        unit = gp_Vec()
        for _, _, normal in samples:
            unit.Add(normal)
        unit.Normalize()
        heights = [unit.Dot(gp_Vec(*xyz(p))) for _, p, _ in samples]
        depth = sum(heights) / len(heights)
        reach = max(strokes[i]["radius"] for i, _, _ in samples)
        low = min(heights) - min(thickness * .65, reach * .55) * penetration
        if penetration > 1:
            low -= min(reach * .65, .5)
        high = (max(heights) if adaptive else depth) + thickness
        mask_strokes = []
        def project(p):
            return list(xyz(p.Translated(unit.Multiplied(depth - unit.Dot(gp_Vec(*xyz(p)))))))
        for order, stroke in enumerate(strokes):
            if stroke["erase"]:
                run = []
                for p, n in zip(stroke["points"], stroke["normals"]):
                    point = gp_Pnt(*p)
                    if (gp_Vec(*n).Normalized().Dot(unit) > .4 and
                            abs(gp_Vec(center, point).Dot(unit)) < max(.15, stroke["radius"] * .75)):
                        if not run:
                            mask_strokes.append(dict(radius=stroke["radius"], erase=True, points=run))
                        run.append(project(point))
                    else:
                        run = []
                continue
            # A continuous path can leave this group and later return. Never bridge the gap.
            run = []
            for i, p, _ in samples:
                if i != order:
                    continue
                q = project(p)
                if not run or math.dist(q, run[-1]) > stroke["radius"] * 1.5:
                    run = []
                    mask_strokes.append(dict(radius=stroke["radius"], erase=False, points=run))
                if not run or math.dist(q, run[-1]) > 1e-5:
                    run.append(q)
        # Collapse redundant collinear capsules to keep OCCT away from tiny seams.
        for path in mask_strokes:
            reduced = []
            for q in path["points"]:
                if len(reduced) >= 2:
                    a, b = reduced[-2:]
                    span = gp_Vec(gp_Pnt(*a), gp_Pnt(*q))
                    mid = gp_Vec(gp_Pnt(*a), gp_Pnt(*b))
                    if (0 < mid.Dot(span) < span.SquareMagnitude() and
                            mid.Crossed(span).Magnitude() < min(.035, path["radius"] * .012) * span.Magnitude()):
                        reduced.pop()
                reduced.append(q)
            path["points"] = reduced
        try:
            mask = paint_mask(mask_strokes, gp_Dir(unit), depth)
        except CADError as error:
            if str(error) == "paint_empty":
                continue
            raise
        for face in members(mask, TopAbs_FACE, as_face):
            base = translate(face, unit.Multiplied(low - depth))
            prism = BRepPrimAPI_MakePrism(base, unit.Multiplied(high-low), True, True)
            require(prism.IsDone(), "paint_fit")
            blank = prism.Shape()
            if rounding:
                try:
                    blank = round_upper_rim(blank, [as_face(prism.LastShape())], thickness, min(limit,reach*.85) if adaptive else limit, radii, adaptive)
                except CADError:
                    radii.append(0)
            blanks.append(blank)
    require(blanks, "paint_empty")
    blank = blanks[0]
    if len(blanks) > 1:
        join = BRepAlgoAPI_Fuse()
        join.SetArguments(shape_list(blank))
        join.SetTools(shape_list(*blanks[1:]))
        join.Build()
        require(join.IsDone(), "paint_fit")
        blank = join.Shape()
        validated(blank)
    if trim is not None:
        blank = trim_model(blank, trim, single=False)
    cut = BRepAlgoAPI_Cut(blank, body)
    require(cut.IsDone() and not cut.Shape().IsNull(), "paint_fit")
    parts = validated(cut.Shape())
    # Only faces inherited from the anatomy count as contact. A floating fragment is an error.
    anatomy = TopTools_IndexedMapOfShape()
    for face in follow_faces(cut, members(body, TopAbs_FACE, as_face)):
        anatomy.Add(face)
    erasers = [(i, s) for i,s in enumerate(strokes) if s["erase"]]
    hits = [(p,n) for index, stroke in enumerate(strokes) if not stroke["erase"]
            for p,n in zip(stroke["points"], stroke["normals"])
            if not any(i > index and erased_hit(p,n,s) for i,s in erasers)]
    contacts = []
    attached = []
    for part in parts:
        faces = [face for face in members(part, TopAbs_FACE, as_face) if anatomy.Contains(face)]
        if not faces:
            continue
        imprint = assembly(faces)
        # A deeper retry can expose a disconnected island on the other
        # side of a thin cortex. Only retain components supported by paint.
        if trim is None:
            probe = IntCurvesFace_ShapeIntersector()
            probe.Load(imprint, 1e-5)
            if not any(hit_on_contact(probe, imprint, p, n) for p,n in hits):
                continue
        props = GProp_GProps()
        BRepGProp.SurfaceProperties_s(imprint, props)
        if props.Mass() > 1e-6:
            contacts.extend(faces)
            attached.append(part)
            contact.append(props.Mass())
    require(attached, "paint_contact")
    if trim is None:
        probe = IntCurvesFace_ShapeIntersector()
        imprint = assembly(contacts)
        probe.Load(imprint, 1e-5)
        for p,n in hits:
            require(hit_on_contact(probe, imprint, p, n), "paint_contact")
    return sorted(attached, key=bounds)


def paint_solid(body, strokes, values, trim, skin=None, contact_faces=None):
    require(len(values) == 6 and values[3] > 1e-6, "dimensions")
    direction = gp_Dir(*values[:3])
    thickness, base_depth, sampled_low = values[3:]
    mask = paint_mask(strokes, direction, base_depth)
    # The painted area reaches past each hit point and may wrap onto a lower part of the face.
    brush_reach = 2 * max(stroke["radius"] for stroke in strokes if not stroke["erase"])
    formed = fit_surface_mask(body, mask, gp_Vec(direction), thickness, base_depth, sampled_low - brush_reach, skin=skin, contact_faces=contact_faces)
    if trim is not None:
        formed = trim_model(formed, trim, single=False, skin=skin)
    return sorted(validated(formed), key=bounds)


def trim_model(shape, values, single=True, skin=None):
    require(len(values) == 6 and all(map(math.isfinite, values)), "dimensions")
    origin = gp_Pnt(*values[:3])
    normal = gp_Dir(*values[3:])
    plane = BRepBuilderAPI_MakeFace(gp_Pln(origin, normal)).Face()
    half = BRepPrimAPI_MakeHalfSpace(plane, origin.Translated(gp_Vec(normal)))
    clip = BRepAlgoAPI_Common(shape, half.Solid())
    require(clip.IsDone(), "patch_fit")
    parts = validated(clip.Shape())
    require(not single or len(parts) == 1, "patch_fit")
    section = BRepAlgoAPI_Section(clip.Shape(), plane, True)
    require(section.IsDone() and any(members(section.Shape(), TopAbs_EDGE, as_edge)), "guide_edge")
    if skin is not None:
        skin[:] = follow_faces(clip, skin)
    return parts[0] if single else clip.Shape()


def build_feature(program):
    sections = program["sections"]
    values = program.get("values", [])
    require(all(map(math.isfinite, values)), "dimensions")
    if len(sections) == 1:
        require(len(values) == 5, "dimensions")
        return extrude(sections[0], values[:3], values[3], values[4] != 0)
    require(len(sections) == 2 and len(sections[0]) == len(sections[1]), "loft")
    zero = gp_Vec(0, 0, 0)
    wires = [profile_wire(section, zero) for section in sections]
    faces = []
    for wire in wires:
        builder = BRepBuilderAPI_MakeFace(wire, True)
        require(builder.IsDone() and BRepCheck_Analyzer(builder.Face()).IsValid(), "profile")
        faces.append(builder.Face())

    intersection = BRepAlgoAPI_Section(*faces, True)
    require(intersection.IsDone(), "loft")
    for edge in members(intersection.Shape(), TopAbs_EDGE, as_edge):
        curve = BRepAdaptor_Curve(edge)
        middle = curve.Value((curve.FirstParameter() + curve.LastParameter()) * 0.5)
        require(all(BRepClass_FaceClassifier(face, middle, 1e-7).State() != TopAbs_IN
                    for face in faces), "loft")

    loft = BRepOffsetAPI_ThruSections(True, False, 1e-7)
    # Both wires share matching topology and the chosen seam.
    loft.CheckCompatibility(False)
    for wire in wires:
        loft.AddWire(wire)
    loft.Build()
    if loft.IsDone():
        return loft.Shape()
    return hinged_loft(sections, faces)


def hinged_loft(sections, faces):
    pairs = list(zip(*sections))
    tolerance = 1e-7

    def coincides(a, b):
        return len(a) == len(b) and all(math.dist(p, q) <= tolerance for p, q in zip(a, b))

    # ThruSections cannot always close a profile whose matching edges share a hinge.
    # Sew the two caps and construct ruled faces only where there is area between edges.
    require(any(coincides(a, b) for a, b in pairs), "loft")
    sewing = BRepBuilderAPI_Sewing(tolerance)
    for face in faces:
        sewing.Add(face)
    zero = gp_Vec(0, 0, 0)
    for a, b in pairs:
        if not coincides(a, b):
            wall = BRepFill.Face_s(make_profile_edge(a, zero), make_profile_edge(b, zero))
            require(not wall.IsNull(), "loft")
            sewing.Add(wall)
    sewing.Perform()
    require(sewing.NbFreeEdges() == 0, "loft")
    shells = list(members(sewing.SewedShape(), TopAbs_SHELL, as_shell))
    require(len(shells) == 1, "loft")
    body = BRepBuilderAPI_MakeSolid(shells[0]).Solid()
    require(BRepLib.OrientClosedSolid_s(body), "loft")
    return body

def guide_letters(text):
    """Fixed stroke outlines for short vertebral IDs, including closed counters."""
    from OCP.BRepBuilderAPI import BRepBuilderAPI_MakePolygon
    shapes = {
        'L': ['00 50 51 11 17 07'],
        'T': ['07 57 56 36 30 20 26 06'],
        'C': ['10 50 51 11 16 56 57 17 06 01'],
        'S': ['00 40 51 53 44 14 16 56 57 17 06 04 13 43 41 01'],
        '0': ['10 40 51 56 47 17 06 01','11 16 46 41'],
        '1': ['10 40 41 31 37 27 15 25 21 11'],
        '2': ['00 50 51 11 13 43 54 56 47 07 06 46 44 14 03'],
        '3': ['00 40 51 56 47 07 06 46 44 24 23 43 41 01'],
        '4': ['30 40 42 52 53 43 47 37 33 13 17 07 02 32'],
        '5': ['00 40 51 53 44 14 16 56 57 07 03 43 41 01'],
        '6': ['10 40 51 53 44 14 16 46 47 17 06 01','11 13 43 41'],
        '7': ['10 20 56 57 07 06 46'],
        '8': ['10 40 51 56 47 17 06 01','11 13 43 41','14 16 46 44'],
        '9': ['00 40 51 56 47 17 06 04 13 43 41 01','14 16 46 44']
    }
    def signed(ring):
        return sum(a[0]*b[1]-a[1]*b[0] for a,b in zip(ring,ring[1:]+ring[:1]))
    glyphs = []
    for pos, char in enumerate(text):
        for i, loop in enumerate(shapes[char]):
            ring = [(int(v[0]), int(v[1])) for v in loop.split()]
            if (signed(ring)>0) != (i==0):
                ring.reverse()
            polygon = BRepBuilderAPI_MakePolygon()
            for u,v in ring:
                polygon.Add(gp_Pnt((6.3*pos+u)*.4, v*.4, 0))
            polygon.Close()
            if not i:
                builder = BRepBuilderAPI_MakeFace(polygon.Wire(), True)
            else:
                builder.Add(polygon.Wire())
        require(builder.IsDone() and BRepCheck_Analyzer(builder.Face()).IsValid(), "mark_name")
        glyphs.append(builder.Face())
    return glyphs


def emboss_guide(bone, guide, label):
    """Place text on a supported outer patch. Reject holes, undersides and steep steps."""
    from OCP.gp import gp_Ax3
    from OCP.BRepTools import BRepTools
    import re
    match = re.fullmatch(r"(?:vertebrae[_ -])?([CTLS]\d{1,2})(?:-OU\d*)?", label.strip(), re.I)
    text = match[1].upper() if match else label.strip()
    require(0 < len(text) <= 10 and all(c.isalnum() or c in '-_ ' for c in text), "mark_name")
    require(len(validated(guide)) == 1, "mark_space")
    if all(c in "CTLS0123456789" for c in text):
        glyphs = guide_letters(text)
        bbox = bounds(assembly(glyphs))
    else:
        from OCP.StdPrs import StdPrs_BRepFont, StdPrs_BRepTextBuilder
        from OCP.NCollection import NCollection_String
        root = Path(__file__).resolve().parents[1]
        path = next((p / 'Manrope.ttf' for p in (root.parent/'Fonts', root/'gui/Fonts')
                     if (p/'Manrope.ttf').is_file()), None)
        font = StdPrs_BRepFont()
        require(path and font.Init(NCollection_String(str(path)), 4., 0), "mark_name")
        require(all(font.FTFont().HasSymbol(ord(c)) for c in text if c != ' '), "mark_name")
        outlines = StdPrs_BRepTextBuilder().Perform(font, NCollection_String(text), gp_Ax3())
        bbox = bounds(outlines)
        glyphs = list(members(outlines, TopAbs_FACE, as_face))
        require(glyphs and all(BRepCheck_Analyzer(g).IsValid() for g in glyphs), "mark_name")
    width, height = bbox[3]-bbox[0], bbox[4]-bbox[1]
    require(min(width, height) > .1, "mark_name")
    def area(face):
        props = GProp_GProps()
        BRepGProp.SurfaceProperties_s(face, props)
        return props.Mass()
    bone_ray = IntCurvesFace_ShapeIntersector()
    bone_ray.Load(bone, 1e-6)
    faces = sorted(members(guide, TopAbs_FACE, as_face), key=area, reverse=True)
    for face in faces[:32]:
        surface = BRepAdaptor_Surface(face)
        if surface.GetType() == GeomAbs_Cylinder:
            continue
        u0,u1,v0,v1 = BRepTools.UVBounds_s(face)
        for a,b in ((.5,.5),(.15,.2),(.85,.8),(.15,.8),(.85,.2),(.25,.5),(.75,.5),(.5,.25),(.5,.75),(.25,.25),(.75,.75),(.75,.25),(.25,.75)):
            p,du,dv = gp_Pnt(),gp_Vec(),gp_Vec()
            surface.D1(u0+a*(u1-u0), v0+b*(v1-v0), p,du,dv)
            n = du.Crossed(dv)
            if n.Magnitude() < 1e-8:
                continue
            n.Normalize()
            if face.Orientation() == TopAbs_REVERSED:
                n.Reverse()
            axis = gp_Dir(n)
            bone_ray.Perform(gp_Lin(p, axis), -50., 1.)
            if not bone_ray.IsDone() or not bone_ray.NbPnt():
                continue
            t = max(bone_ray.WParameter(i+1) for i in range(bone_ray.NbPnt()))
            if t > -.5:
                continue
            for x in (du.Normalized(), n.Crossed(du).Normalized()):
                y = n.Crossed(x)
                def point(u,v,w):
                    return p.Translated(x.Multiplied(u).Added(y.Multiplied(v)).Added(n.Multiplied(w)))
                def box(z,h):
                    frame = gp_Ax2(point(-width/2-.35,-height/2-.35,z),axis,gp_Dir(x))
                    return BRepPrimAPI_MakeBox(frame,width+.7,height+.7,h).Shape()
                try:
                    # Entire footprint has to be backed by material, including counters.
                    seat = box(-.32,.14)
                    test = BRepAlgoAPI_Cut(seat, guide)
                    if not test.IsDone() or solids(test.Shape()):
                        continue
                    for obstacle, zone in ((bone,box(-.32,.85)), (guide,box(.16,.45))):
                        check = BRepAlgoAPI_Common(zone, obstacle)
                        require(check.IsDone() and not solids(check.Shape()), "mark_space")
                    start = point(-width/2-bbox[0],-height/2-bbox[1],-.26)
                    pose = gp_Trsf()
                    pose.SetDisplacement(gp_Ax3(),gp_Ax3(start,axis,gp_Dir(x)))
                    raised = guide
                    for glyph in glyphs:
                        placed = BRepBuilderAPI_Transform(glyph,pose,True).Shape()
                        stamp = BRepPrimAPI_MakePrism(placed,n.Multiplied(.71)).Shape()
                        raised = fuse(raised,stamp)
                    require(volume(raised) > volume(guide)+1e-4, "mark_space")
                    return raised
                except (CADError, RuntimeError):
                    continue
    raise CADError("mark_space")


def assembly(shapes):
    result = TopoDS_Compound()
    builder = BRep_Builder()
    builder.MakeCompound(result)
    for shape in shapes:
        builder.Add(result, shape)
    return result


def run(request, directory):
    mode = request["action"]
    used_raw_outline = False
    contact, local_radii, sleeve_radii = [], [], []
    planned_sleeve = request.get("plannedSleeve")
    adaptive = request.get("autoRim", False)
    protected = [] if mode in ("surfacePatch", "paintSolid") and not request.get("modelTrim") else None
    require(planned_sleeve is None or all(map(math.isfinite, planned_sleeve)), "dimensions")
    skin = [] if request.get("roundUpper") and mode in ("surfaceArch", "surfacePatch", "paintSolid") else None
    inputs = request.get("inputs", [])
    names = [item["name"] for item in inputs]
    values = request.get("values", [])
    require(all(math.isfinite(value) for value in values), "dimensions")

    if mode in ("export", "exportModels") and len(inputs) == 1:
        source = inputs[0]["path"]
        shape = read_step(source)
        if mode == "export":
            validated(shape)
        shutil.copyfile(source, directory / "export.step")
        return {"bodies": [], "failures": []}
    originals = {}
    if mode == "exportModels":
        shapes = [read_step(item["path"]) for item in inputs]
        require(shapes, "empty")
        write_step(shapes[0] if len(shapes) == 1 else assembly(shapes), directory / "export.step")
        return {"bodies": [], "failures": []}
    if mode in ("import", "readSTEP", "trajectoryCylinder"):
        result = []
        failures = []
        for index, item in enumerate(inputs):
            name = item["name"]
            try:
                shape = read_step(item["path"])
                components = solids(shape)
                if mode == "readSTEP" and TopExp_Explorer(shape, TopAbs_FACE, TopAbs_SOLID).More():
                    if components:
                        validated(shape)
                    components = [shape]
                else:
                    components = validated(shape)
                if len(components) == 1 and mode in ("readSTEP", "import") and (
                        mode == "readSTEP" or not TopExp_Explorer(shape, TopAbs_FACE, TopAbs_SOLID).More()):
                    originals[index] = item["path"]
                    components = [shape]
                for position, solid in enumerate(components):
                    label = name if position == 0 else f"{name} · {position + 1}"
                    result.append((solid, label, index))
            except CADError as error:
                failures.append({"name": name, "error": str(error)})
        if mode == "trajectoryCylinder":
            require(len(values) == 7, "dimensions")
            start, end, diameter = values[:3], values[3:6], values[6]
            length = math.dist(start, end)
            require(length > 1e-6 and diameter > 1e-6, "dimensions")
            axis = gp_Dir(*(b - a for a, b in zip(start, end)))
            position = gp_Ax2(gp_Pnt(*start), axis)
            cylinder = BRepPrimAPI_MakeCylinder(position, diameter / 2, length).Shape()
            result.append((cylinder, request["name"], None))
    else:
        shapes = [read_step(item["path"]) for item in inputs]
        for shape in shapes:
            validated(shape)
        failures = []
        if mode == "subtract":
            result = [(subtract(*shapes), names[0], 0)]
        elif mode == "fuse":
            require(len(shapes) == 2, "fuse")
            result = [(fuse(*shapes), request["name"], None)]
        elif mode == "split":
            pieces = split(shapes[0], values[:3], values[3:6])
            result = [(piece, f"{names[0]} · {i + 1}", 0) for i, piece in enumerate(pieces)]
        elif mode == "knife":
            require(len(values) == 4 and values[3] in (0, 1), "knife_path")
            result = []
            for index, (shape, name) in enumerate(zip(shapes, names)):
                try:
                    pieces = knife_pieces(shape, request.get("segments", []), values[:3], values[3] == 1)
                except CADError as error:
                    if str(error) != "no_split":
                        raise
                    continue
                result.extend((piece, f"{name} · {i + 1}", index) for i, piece in enumerate(pieces))
            require(result, "knife_no_split")
        elif mode in ("rotate", "move"):
            transform = gp_Trsf()
            if mode == "rotate":
                center, axis, angle = values[:3], values[3:6], values[6]
                transform.SetRotation(gp_Ax1(gp_Pnt(*center), gp_Dir(*axis)), math.radians(angle))
            else:
                transform.SetTranslation(gp_Vec(*values))
            result = [(BRepBuilderAPI_Transform(shape, transform, True).Shape(), name, index)
                      for index, (shape, name) in enumerate(zip(shapes, names))]
        elif mode == "guideSleeve":
            anatomy = read_step(request["anatomyPath"]) if request.get("anatomyPath") else None
            shape, dimensions = guide_sleeve(shapes, values, sleeve_radii if request.get("previewOnly") else None,
                                             request.get("autoJunction", False), anatomy)
            result = [(shape, request["name"], None)]
        elif mode == "emboss":
            require(len(shapes) == 2, "mark_space")
            result = [(emboss_guide(*shapes, names[0]), names[1], None)]
        elif mode == "sleeve":
            shape = sleeve_along_axis(shapes, values)
            result = [(shape, names[0] if shapes else request["name"], 0 if shapes else None)]
        elif mode == "chamfer":
            result = [(chamfer(shapes[0], int(values[0]), values[1]), names[0], 0)]
        elif mode == "box":
            require(min(values[3:6]) > 0, "dimensions")
            origin = gp_Pnt(*(p - size / 2 for p, size in zip(values[:3], values[3:6])))
            result = [(BRepPrimAPI_MakeBox(origin, *values[3:6]).Shape(), request["name"], None)]
        elif mode == "cylinder":
            radius, height = values[3:5]
            require(min(radius, height) > 0, "dimensions")
            x, y, z = values[:3]
            origin = gp_Ax2(gp_Pnt(x, y, z - height / 2), gp_Dir(0, 0, 1))
            result = [(BRepPrimAPI_MakeCylinder(origin, radius, height).Shape(), request["name"], None)]
        elif mode == "extrude":
            require(len(values) == 5, "dimensions")
            shape = extrude(request.get("segments", []), values[:3], values[3], values[4] != 0)
            result = [(shape, request["name"], None)]
        elif mode in ("combineSketches", "sectionSolid", "paintSolid"):
            if mode == "sectionSolid":
                require(len(shapes) == 1, "section_face")
                pieces = section_solid(shapes[0], values)
            elif mode == "paintSolid":
                require(len(shapes) == 1, "paint_fit")
                strokes = request.get("brush", [])
                if strokes and "normals" in strokes[0]:
                    require(len(values) == 6, "dimensions")
                    pieces = local_paint(shapes[0], strokes, values[3], request.get("modelTrim"),
                                         skin is not None, request.get("rimLimit", .8), local_radii, contact, adaptive)
                    skin = None
                else:
                    pieces = paint_solid(shapes[0], strokes, values, request.get("modelTrim"), skin, protected)
            else:
                pieces = combine_sketches(request.get("outlines", []), values)
            name = request["name"]
            result = [(piece, name if len(pieces) == 1 else f"{name} · {index + 1}", None)
                      for index, piece in enumerate(pieces)]
        elif mode == "cutSection":
            require(len(shapes) == 1, "cut_section")
            return {"sectionPaths": section_paths(shapes[0], values)}
        elif mode == "cutGuide":
            require(len(shapes) == 1, "guide_outline")
            geometry = cut_guide(shapes[0], request.get("outlines", []), values)
            result = [(geometry, request["name"], None)]
        elif mode == "surfaceArch":
            require(len(shapes) == 1, "arch_points")
            geometry = surface_arch(shapes[0], request.get("surfacePoints", []), values, skin)
            result = [(geometry, request["name"], None)]
        elif mode == "surfacePatch":
            require(len(shapes) == 1, "patch_fit")
            try:
                geometry = surface_patch(shapes[0], request.get("segments", []), values, skin, protected)
                check_outline_hits(protected, request.get("surfacePoints", []), values[:3])
            except (CADError, RuntimeError):
                if not request.get("rawSegments"):
                    raise
                if skin is not None:
                    skin.clear()
                if protected is not None:
                    protected.clear()
                geometry = surface_patch(shapes[0], request["rawSegments"], values, skin, protected)
                check_outline_hits(protected, request.get("surfacePoints", []), values[:3])
                used_raw_outline = True
            result = [(geometry, request["name"], None)]
        elif mode == "buildFeatures":
            result = [(build_feature(program), program["name"], None)
                      for program in request.get("programs", [])]
        elif mode == "export":
            require(shapes, "empty")
            write_step(shapes[0] if len(shapes) == 1 else assembly(shapes), directory / "export.step")
            return {"bodies": [], "failures": []}
        else:
            raise CADError("unknown")
    if planned_sleeve is not None:
        require(len(result) == 1, "guide_single_base")
    bodies = []
    radii = []
    for shape, name, source in result:
        try:
            if mode != "paintSolid" and request.get("modelTrim") is not None:
                shape = trim_model(shape, request["modelTrim"], skin=skin)
            if skin is not None:
                try:
                    thickness = values[1] if mode == "surfaceArch" else values[3]
                    shape = round_upper_rim(shape, skin, thickness, request.get("rimLimit", 0.8), radii, adaptive, protected)
                except Exception:
                    # Preserve the unmodified solid for inspection. Never silently commit a sharp rim.
                    if not (request.get("previewOnly") or mode in ("surfaceArch", "surfacePatch")):
                        raise
                    radii.append(0)
            if protected and len(result) == 1:
                for face in protected:
                    props = GProp_GProps()
                    BRepGProp.SurfaceProperties_s(face, props)
                    contact.append(props.Mass())
            if planned_sleeve is not None:
                shape, dimensions = guide_sleeve([shape], planned_sleeve,
                    sleeve_radii if request.get("previewOnly") else None,
                    request.get("autoJunction", False), shapes[0])
            item = publish(shape, name, directory, len(bodies), allow_surface=mode == "readSTEP",
                           original=originals.get(source))
            item["source"] = source
            bodies.append(item)
        except CADError as error:
            if mode != "import" and (mode != "trajectoryCylinder" or source is None):
                raise
            failures.append({"name": name, "error": str(error)})
    response = {"bodies": bodies, "failures": failures}
    if skin is not None:
        response["rimRadii"] = radii
    if sleeve_radii:
        response["junctionRadius"] = sleeve_radii[0]
    if local_radii:
        response["rimRadii"] = local_radii
    if contact and planned_sleeve is None:
        response["contactArea"] = sum(contact)
    if used_raw_outline:
        response["usedRawOutline"] = True
    if mode == "guideSleeve" or planned_sleeve is not None:
        response["guideDimensions"] = dimensions
    return response


def main():
    path = Path(sys.argv[1])
    output = path.parent / "response.json"
    request = json.loads(path.read_text(encoding="utf-8"))
    try:
        response = run(request, path.parent)
    except CADError as error:
        response = {"error": str(error)}
    except RuntimeError as error:
        response = {"error": request["action"], "detail": str(error)}
    output.write_text(json.dumps(response, allow_nan=False), encoding="utf-8")


if __name__ == "__main__":
    main()
