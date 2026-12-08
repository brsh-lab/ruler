# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 BRSH lab

"""Blender entry point. Verify an attached sheet lies inside the shell."""
import bmesh
import bpy
from mathutils import Vector
from mathutils.bvhtree import BVHTree
from pathlib import Path
import random
import struct
import sys


def load(path):
    if 'FINISHED' not in bpy.ops.wm.stl_import(filepath=str(path)):
        raise RuntimeError(f'Cannot read {path.name}')
    return bpy.context.view_layer.objects.active


def check_inside(body, sheet):
    tree = BVHTree.FromObject(body, bpy.context.evaluated_depsgraph_get())
    generator = random.Random(447)
    directions = [
        Vector(tuple(generator.uniform(-1, 1) for _ in range(3))).normalized()
        for _ in range(31)
    ]

    def odd_crossings(point, direction):
        crossings = 0
        for _ in range(300):
            hit, _, _, _ = tree.ray_cast(point, direction)
            if hit is None:
                return crossings % 2 == 1
            crossings += 1
            point = hit + 0.0001 * direction
        raise RuntimeError('Ray intersection count exceeded its limit')

    def check(points):
        strictly_inside = 0
        for p in points:
            if tree.find_nearest(p)[-1] < 0.0001:
                continue
            if sum(odd_crossings(p, direction) for direction in directions) < 29:
                raise RuntimeError('Attached sheet extends outside the shell or has ambiguous containment')
            strictly_inside += 1
        return strictly_inside

    inside = check(face.center for face in sheet.polygons)
    if not inside:
        raise RuntimeError('The sheet has no interior sample')
    check(v.co for v in sheet.vertices)
    check((sheet.vertices[e.vertices[0]].co + sheet.vertices[e.vertices[1]].co) / 2
          for e in sheet.edges)
    print(f'Confirmed {inside} sheet triangle centroids inside the exterior shell', flush=True)


def simplify(body, destination, target):
    bpy.ops.object.select_all(action='DESELECT')
    body.select_set(True)
    bpy.context.view_layer.objects.active = body
    modifier = body.modifiers.new('Reduce exterior triangles', 'DECIMATE')
    modifier.ratio = target / len(body.data.polygons)
    bpy.ops.object.modifier_apply(modifier=modifier.name)
    mesh = body.data
    bm = bmesh.new()
    try:
        bm.from_mesh(mesh)
        bmesh.ops.remove_doubles(bm, verts=list(bm.verts), dist=0.00005)
        bmesh.ops.dissolve_degenerate(bm, edges=list(bm.edges), dist=0.00005)
        bmesh.ops.triangulate(bm, faces=list(bm.faces))
        bm.to_mesh(mesh)
    finally:
        bm.free()
    mesh.calc_loop_triangles()
    with destination.open('xb') as output:
        output.write(bytes(80) + struct.pack('<I', len(mesh.loop_triangles)))
        for triangle in mesh.loop_triangles:
            vertices = (body.matrix_world @ mesh.vertices[i].co for i in triangle.vertices)
            output.write(struct.pack('<12fH', 0, 0, 0, *(x for p in vertices for x in p), 0))


def main():
    args = sys.argv[sys.argv.index('--') + 1:]
    bpy.ops.wm.read_factory_settings(use_empty=True)
    if args[0] == '--simplify-only':
        _, source, result, target = args
        simplify(load(Path(source)), Path(result), int(target))
        return
    exterior, interior, result = map(Path, args)
    body = load(exterior)
    sheet = load(interior)
    check_inside(body, sheet.data)
    if len(body.data.polygons) > 30_000:
        simplify(body, result, 24_000)


if __name__ == '__main__':
    main()
