# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 BRSH lab

"""Run in Blender background mode to generate an experimental closed quad cage."""
import argparse
import math
from pathlib import Path
import sys

import bpy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--quads', type=int, default=6000)
    parser.add_argument('--normalize', action='store_true')
    args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
    if not 100 <= args.quads <= 30000:
        parser.error('--quads must be between 100 and 30000')
    if args.output.exists():
        parser.error('output OBJ already exists')

    source = args.source.resolve(strict=True)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    if 'FINISHED' not in bpy.ops.wm.stl_import(filepath=str(source)):
        raise RuntimeError('Blender could not import the STL')
    mesh = bpy.context.view_layer.objects.active
    center, scale = (0., 0., 0.), 1.
    if args.normalize:
        vertices = mesh.data.vertices
        lows = [min(vertex.co[i] for vertex in vertices) for i in range(3)]
        highs = [max(vertex.co[i] for vertex in vertices) for i in range(3)]
        span = max(high - low for low, high in zip(lows, highs))
        if span <= 0 or not math.isfinite(span):
            raise ValueError('STL has invalid coordinate extent')
        center = tuple((low + high) / 2 for low, high in zip(lows, highs))
        # QuadriFlow has numerical thresholds in mesh space. Work at a
        # predictable size and restore coordinates when exporting the cage.
        scale = 10. ** math.ceil(math.log10(1000. / span))
        for vertex in vertices:
            vertex.co = tuple((vertex.co[i] - center[i]) * scale for i in range(3))
        mesh.data.update()

    result = bpy.ops.object.quadriflow_remesh(
        use_mesh_symmetry=False,
        use_preserve_sharp=False,
        use_preserve_boundary=False,
        mode='FACES',
        target_faces=args.quads,
        seed=0,
    )
    faces = mesh.data.polygons
    if 'FINISHED' not in result or not faces or any(len(face.vertices) != 4 for face in faces):
        raise RuntimeError('QuadriFlow failed to generate an all-quad cage')

    with args.output.open('x') as out:
        for vertex in mesh.data.vertices:
            point = (tuple(vertex.co[i] / scale + center[i] for i in range(3))
                     if args.normalize else mesh.matrix_world @ vertex.co)
            out.write(f'v {point[0]:.17g} {point[1]:.17g} {point[2]:.17g}\n')
        for face in faces:
            indices = ' '.join(str(index + 1) for index in face.vertices)
            out.write(f'f {indices}\n')
    print(f'QuadriFlow: {len(faces)} quads → {args.output}')


if __name__ == '__main__':
    main()
