"""Close numerical seams in binary STL while retaining every triangle."""
import math
import struct
from collections import defaultdict

from check_remesh import norm, stl, sub
from verify_global import cross


def _closed(triangles):
    edge_balance = defaultdict(list)
    seen = set()
    for a, b, c in triangles:
        if len({a, b, c}) != 3:
            return False
        key = tuple(sorted((a, b, c)))
        if key in seen:
            return False
        seen.add(key)
        for start, end in ((a, b), (b, c), (c, a)):
            edge_balance[tuple(sorted((start, end)))].append(start < end)
    return bool(edge_balance) and all(len(uses) == 2 and uses[0] != uses[1]
                                      for uses in edge_balance.values())


def close_numerical_seams(source, destination, tolerance):
    """Return maximum displacement in mm, or None when no repair is applied."""
    triangles = stl(source)
    if not triangles or len(triangles) > 30000 or _closed(triangles):
        return None
    if not all(math.isfinite(value) for triangle in triangles for point in triangle for value in point):
        return None

    # Keep a representative from the original mesh instead of snapping all points.
    groups = {}
    repaired = []
    displacement = 0.0
    for triangle in triangles:
        welded = []
        for point in triangle:
            key = tuple(round(value, 6) for value in point)
            representative = groups.setdefault(key, point)
            displacement = max(displacement, math.dist(point, representative))
            welded.append(representative)
        repaired.append(welded)

    if not 0 < displacement <= min(tolerance / 100, 0.000002) or not _closed(repaired):
        return None
    with destination.open('xb') as output:
        output.write(b'Quadloom numerical seam repair'.ljust(80, b'\0'))
        output.write(struct.pack('<I', len(repaired)))
        for triangle in repaired:
            output.write(struct.pack('<12fH', 0, 0, 0, *(v for p in triangle for v in p), 0))
    return displacement


def repair_microfacets(source, destination, tolerance):
    """Remove microscopic back-to-back faces and close microscopic edge defects."""
    original = stl(source)
    limit = min(tolerance / 100, .0005)
    if not original or any(not math.isfinite(x) for f in original for p in f for x in p):
        return None
    aliases = {}

    def clean():
        groups = {}
        removed = []
        for triangle in original:
            f = tuple(aliases.get(p, p) for p in triangle)
            if len(set(f)) != 3 or norm(cross(sub(f[1], f[0]), sub(f[2], f[0]))) < 1e-12:
                removed.append(triangle)
                continue
            key = tuple(sorted(f))
            start = f.index(key[0])
            orientation = f[(start + 1) % 3] == key[1]
            groups.setdefault(key, {}).setdefault(orientation, []).append((triangle, f))
        keep = []
        for sides in groups.values():
            if len(sides) == 2:
                removed.extend(t for entries in sides.values() for t, _ in entries)
            else:
                entries = next(iter(sides.values()))
                keep.append(entries[0][1])
                removed.extend(t for t, _ in entries[1:])
        return keep, removed

    def defects(triangles):
        edges = defaultdict(list)
        for f in triangles:
            for a, b in zip(f, f[1:] + f[:1]):
                edges[tuple(sorted((a, b)))].append(a < b)
        return [key for key, uses in edges.items() if len(uses) != 2 or uses[0] == uses[1]]

    if _closed(original):
        return None
    for attempt in range(4):
        triangles, removed = clean()
        bad = defects(triangles)
        if not bad:
            break
        if attempt == 3 or not triangles or any(math.dist(*e) > limit for e in bad):
            return None
        for a, b in sorted(bad):
            lo, hi = sorted((aliases.get(a, a), aliases.get(b, b)))
            if lo == hi:
                continue
            aliases = {k: lo if value == hi else value for k, value in aliases.items()}
            aliases[hi] = lo
    if not removed or not triangles:
        return None

    bound = max((math.dist(a, b) for a, b in aliases.items()), default=0.)
    removed_diameter = max(math.dist(a, b) for f in removed for a, b in zip(f, f[1:] + f[:1]))
    if removed_diameter > limit:
        return None
    if bound > limit:
        return None

    with destination.open('xb') as output:
        output.write(b'Quadloom microscopic STL repair'.ljust(80, b'\0'))
        output.write(struct.pack('<I', len(triangles)))
        for triangle in triangles:
            output.write(struct.pack('<12fH', 0, 0, 0, *(v for p in triangle for v in p), 0))
    return {'removed_facets': len(removed), 'displaced_vertices': len(aliases),
            'geometry_bound_mm': bound, 'max_removed_facet_diameter_mm': removed_diameter}


def solid_defects(triangles):
    report = dict(boundary_edges=0, non_manifold_edges=0,
                  inconsistent_winding_edges=0, degenerate_triangles=0, nonfinite_triangles=0)
    counts = defaultdict(list)
    for a, b, c in triangles:
        if not all(math.isfinite(x) for point in (a, b, c) for x in point):
            report['nonfinite_triangles'] += 1
            continue
        if norm(cross(sub(b, a), sub(c, a))) < 1e-12:
            report['degenerate_triangles'] += 1
        for start, end in ((a, b), (b, c), (c, a)):
            if start != end:
                counts[tuple(sorted((start, end)))].append(start < end)
    for uses in counts.values():
        if len(uses) == 1:
            report['boundary_edges'] += 1
        elif len(uses) > 2:
            report['non_manifold_edges'] += 1
        elif uses[0] == uses[1]:
            report['inconsistent_winding_edges'] += 1
    return report


def retriangulate_collinear_facets(triangles, destination):
    """Replace a collinear face and its neighbor with two faces on the neighbor."""
    faces = list(triangles)
    uses = defaultdict(set)

    def edges(face):
        return [tuple(sorted((a, b))) for a, b in zip(face, face[1:] + face[:1])]

    def area_vector(face):
        a, b, c = face
        return cross(sub(b, a), sub(c, a))

    for index, face in enumerate(faces):
        for edge in edges(face):
            uses[edge].add(index)
    pending = {i for i, face in enumerate(faces) if norm(area_vector(face)) < 1e-12}
    total = len(pending)
    while pending:
        progress = False
        for index in sorted(pending):
            face = faces[index]
            if len(set(face)) != 3 or area_vector(face) != (0., 0., 0.):
                return 0
            diagonal = max(edges(face), key=lambda e: math.dist(*e))
            neighbor = uses[diagonal] - {index}
            if len(neighbor) != 1:
                continue
            other, = neighbor
            if other in pending:
                continue
            middle, = set(face) - set(diagonal)
            a, b, c = faces[other]
            # Align the adjacent triangle with the edge to be split.
            while tuple(sorted((a, b))) != diagonal:
                a, b, c = b, c, a
            replacements = ((a, middle, c), (middle, b, c))
            if any(norm(area_vector(f)) < 1e-12 for f in replacements):
                continue
            for i, replacement in zip((index, other), replacements):
                for edge in edges(faces[i]):
                    uses[edge].remove(i)
                faces[i] = replacement
                for edge in edges(replacement):
                    uses[edge].add(i)
            pending.remove(index)
            progress = True
        if not progress:
            return 0
    if not total or not _closed(faces):
        return 0
    with destination.open('xb') as output:
        output.write(b'Quadloom exact collinear facet repair'.ljust(80, b'\0'))
        output.write(struct.pack('<I', len(faces)))
        for face in faces:
            output.write(struct.pack('<12fH', 0, 0, 0, *(v for p in face for v in p), 0))
    return total
