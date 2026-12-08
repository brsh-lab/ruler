"""Reconstruct planar regions of a closed, oriented triangle shell as STEP faces."""
import json
import math
import sys
from collections import defaultdict
from pathlib import Path

from check_remesh import dot, mul, norm, stl, sub


def cross(a, b):
    return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])


def unit(a):
    length = norm(a)
    if not math.isfinite(length) or length < 1e-14:
        raise ValueError("Degenerate STL geometry")
    return mul(a, 1 / length)


def edges(loop):
    return zip(loop, loop[1:] + loop[:1])


def is_rectilinear(source):
    """Identify small orthogonal parts, including parts rotated in STL space."""
    try:
        with source.open('rb') as stream:
            stream.seek(80)
            count = int.from_bytes(stream.read(4), 'little')
        if not 4 <= count <= 30000:
            return False
        axes = []
        for a, b, c in stl(source):
            normal = unit(cross(sub(b,a), sub(c,a)))
            similarities = [abs(dot(axis, normal)) for axis in axes]
            if any(value >= 1 - 1e-9 for value in similarities):
                continue
            if len(axes) == 3 or any(value > 1e-5 for value in similarities):
                return False
            axes.append(normal)
        return len(axes) == 3
    except (AssertionError, ValueError):
        return False


def reconstruct(triangles, epsilon):
    ids, points, faces, normals = {}, [], [], []
    uses = defaultdict(list)
    vertex_faces = defaultdict(set)
    for index, triangle in enumerate(triangles):
        face = []
        for point in triangle:
            if not all(map(math.isfinite, point)):
                raise ValueError("Invalid STL coordinate")
            if point not in ids:
                ids[point] = len(points)
                points.append(point)
            face.append(ids[point])
            vertex_faces[ids[point]].add(index)
        faces.append(face)
        a, b, c = triangle
        normals.append(unit(cross(sub(b, a), sub(c, a))))
        for x, y in edges(face):
            uses[min(x,y), max(x,y)].append((index, x, y))

    neighbors = [[] for _ in faces]
    for key, pair in uses.items():
        if len(pair) != 2 or pair[0][1:] != pair[1][1:][::-1]:
            raise ValueError("STEP requires a closed, consistently oriented STL")
        a, b = pair[0][0], pair[1][0]
        neighbors[a].append((b, key))
        neighbors[b].append((a, key))

    def collect(seed, graph):
        seen = {seed}
        stack = [seed]
        while stack:
            for n in graph(stack.pop()):
                if n not in seen:
                    stack.append(n)
                    seen.add(n)
        return seen

    if len(collect(0, lambda f: (n for n, _ in neighbors[f]))) != len(faces):
        raise ValueError("Planar STEP currently requires one connected shell")
    for vertex, fan in vertex_faces.items():
        if collect(min(fan), lambda f: (n for n, edge in neighbors[f] if vertex in edge)) != fan:
            raise ValueError("Non-manifold STL vertex")

    origin = points[0]
    volume = math.fsum(dot(sub(points[a], origin), cross(sub(points[b], origin), sub(points[c], origin)))
                       for a,b,c in faces) / 6
    if abs(volume) < 1e-12:
        raise ValueError("STL shell has no enclosed volume")
    if volume < 0:
        faces = [face[::-1] for face in faces]
        normals = [mul(n, -1) for n in normals]

    remaining = set(range(len(faces)))
    patches = []
    max_plane_offset = 0.0
    for seed, seed_face in enumerate(faces):
        if seed not in remaining:
            continue
        normal, origin = normals[seed], points[seed_face[0]]
        def coplanar(face):
            return dot(normal, normals[face]) >= 1 - 1e-7 and all(
                abs(dot(normal, sub(points[v], origin))) <= epsilon for v in faces[face]
            )
        region = collect(seed, lambda f: (n for n, _ in neighbors[f] if n in remaining and coplanar(n)))
        remaining.difference_update(region)
        boundary = [(a,b) for f in sorted(region) for a,b in edges(faces[f])
                    if any(use[0] not in region for use in uses[min(a,b), max(a,b)])]
        outgoing = dict(boundary)
        loop = []
        if boundary and len(outgoing) == len(boundary):
            start = boundary[0][0]
            current = start
            while current in outgoing and len(loop) < len(boundary):
                loop.append(current)
                current = outgoing.pop(current)
            if current == start and not outgoing and len(loop) >= 3:
                patches.append((loop, normal))
                anchor = points[loop[0]]
                max_plane_offset = max(max_plane_offset, max(abs(dot(normal, sub(points[v], anchor)))
                                               for f in region for v in faces[f]))
                continue
        # Regions with multiple loops or touching boundaries retain their original faces.
        patches.extend((faces[f], normals[f]) for f in sorted(region))

    oriented = defaultdict(list)
    for loop, _ in patches:
        for a,b in edges(loop):
            oriented[min(a,b),max(a,b)].append(a<b)
    if any(len(v)!=2 or v[0]==v[1] for v in oriented.values()):
        raise ValueError("Reconstructed faces do not form a closed shell")
    return points, faces, patches, max_plane_offset


def write_preview(destination, points, triangles, patches):
    boundaries = {tuple(sorted(edge)) for loop, _ in patches for edge in edges(loop)}
    with destination.open('w') as preview:
        for point in points:
            preview.write('v ' + ' '.join(f'{coordinate:.17g}' for coordinate in point) + '\n')
        for triangle in triangles:
            preview.write('f ' + ' '.join(str(vertex + 1) for vertex in triangle) + '\n')
        for a, b in sorted(boundaries):
            preview.write(f'l {a + 1} {b + 1}\n')


def write_step(destination, points, patches, uncertainty):
    records = []
    def emit(entity):
        records.append(entity)
        return '#' + str(len(records))
    def real(n):
        return format(n, '.16E')
    def triple(point):
        return '(' + ','.join(map(real, point)) + ')'
    def direction(vector):
        return emit("DIRECTION(''," + triple(vector) + ")")
    def refs(items):
        return '(' + ','.join(items) + ')'

    app = emit("APPLICATION_CONTEXT('automotive design')")
    emit(f"APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,{app})")
    product_context = emit(f"PRODUCT_CONTEXT('',{app},'mechanical')")
    product = emit(f"PRODUCT('BRSH Ruler','BRSH Ruler','Planar reconstruction',({product_context}))")
    formation = emit(f"PRODUCT_DEFINITION_FORMATION('','',{product})")
    definition_context = emit(f"PRODUCT_DEFINITION_CONTEXT('part definition',{app},'design')")
    definition = emit(f"PRODUCT_DEFINITION('design','',{formation},{definition_context})")
    shape = emit(f"PRODUCT_DEFINITION_SHAPE('','',{definition})")
    mm = emit("(LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.))")
    rad = emit("(NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.))")
    sr = emit("(NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT())")
    accuracy = emit(f"UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE({real(uncertainty)}),{mm},'distance_accuracy_value','')")
    context = emit(f"(GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT(({accuracy})) GLOBAL_UNIT_ASSIGNED_CONTEXT(({mm},{rad},{sr})) REPRESENTATION_CONTEXT('','3D'))")
    used = sorted({v for loop, _ in patches for v in loop})
    coords = {v: emit("CARTESIAN_POINT(''," + triple(points[v]) + ")") for v in used}
    verts = {v: emit(f"VERTEX_POINT('',{coords[v]})") for v in used}
    shared_edges, faces = {}, []
    for loop, normal in patches:
        first = loop[0]
        x = sub(points[loop[1]], points[first])
        x = unit(sub(x, mul(normal, dot(normal, x))))
        axes = emit(f"AXIS2_PLACEMENT_3D('',{coords[first]},{direction(normal)},{direction(x)})")
        plane = emit(f"PLANE('',{axes})")
        oriented = []
        for a,b in edges(loop):
            lo,hi = sorted((a,b))
            if (lo,hi) not in shared_edges:
                tangent = direction(unit(sub(points[hi], points[lo])))
                vector = emit(f"VECTOR('',{tangent},1.)")
                line = emit(f"LINE('',{coords[lo]},{vector})")
                shared_edges[lo,hi] = emit(f"EDGE_CURVE('',{verts[lo]},{verts[hi]},{line},.T.)")
            sense = '.T.' if a<b else '.F.'
            oriented.append(emit(f"ORIENTED_EDGE('',*,*,{shared_edges[lo,hi]},{sense})"))
        edge_loop = emit(f"EDGE_LOOP('',{refs(oriented)})")
        bound = emit(f"FACE_OUTER_BOUND('',{edge_loop},.T.)")
        faces.append(emit(f"ADVANCED_FACE('',({bound}),{plane},.T.)"))
    shell = emit(f"CLOSED_SHELL('',{refs(faces)})")
    solid = emit(f"MANIFOLD_SOLID_BREP('BRSH Ruler',{shell})")
    rep = emit(f"ADVANCED_BREP_SHAPE_REPRESENTATION('',({solid}),{context})")
    emit(f"SHAPE_DEFINITION_REPRESENTATION({shape},{rep})")
    with destination.open('x') as out:
        out.write("ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('BRSH Ruler planar BRep'),'2;1');\n"
                  "FILE_NAME('surface.step','',('BRSH lab'),('BRSH lab'),'BRSH Ruler','BRSH Ruler','');\n"
                  "FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));\nENDSEC;\nDATA;\n")
        for i, record in enumerate(records, 1):
            out.write(f"#{i}={record};\n")
        out.write("ENDSEC;\nEND-ISO-10303-21;\n")


PLANAR_TRIANGLE_LIMIT = 30000
DENSE_PLANAR_TRIANGLE_LIMIT = 108000

def main(source, destination, tolerance, dense_fallback=False):
    triangles = stl(source)
    limit = DENSE_PLANAR_TRIANGLE_LIMIT if dense_fallback else PLANAR_TRIANGLE_LIMIT
    if not 4 <= len(triangles) <= limit:
        raise ValueError(f"Planar reconstruction supports 4–{limit} triangles")
    epsilon = min(0.00002, tolerance / 2)
    points, faces, patches, offset = reconstruct(triangles, epsilon)
    uncertainty = max(1e-7, offset * 1.01)
    write_step(destination / 'surface.step', points, patches, uncertainty)
    write_preview(destination / 'surface-preview.obj', points, faces, patches)
    report = {
        'mode': 'planar', 'faces': len(patches), 'input_triangles': len(triangles),
        'closed_oriented_shell': True, 'max_plane_offset_mm': offset,
        'curves_reconstructed': False,
    }
    (destination / 'surface_step_check.json').write_text(json.dumps(report, indent=2))
    print(f"Planar STEP: {len(triangles)} input triangles → {len(patches)} faces; "
          f"maximum distance to supporting planes: {offset:.6g} mm.")


if __name__ == '__main__':
    main(Path(sys.argv[1]), Path(sys.argv[2]), float(sys.argv[3]), '--dense-fallback' in sys.argv[4:])
