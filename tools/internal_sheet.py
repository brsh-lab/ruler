"""Separate an attached planar sheet from a uniquely closed STL shell."""
from collections import defaultdict
import struct

from check_remesh import dot, norm, sub
from stl_seams import _closed
from verify_global import cross


def write_stl(path, triangles):
    with path.open('xb') as stream:
        stream.write(bytes(80) + struct.pack('<I', len(triangles)))
        for face in triangles:
            stream.write(struct.pack('<12fH', 0, 0, 0, *(x for p in face for x in p), 0))


def split_attached_sheet(triangles):
    owners = defaultdict(list)
    for index, face in enumerate(triangles):
        if len(set(face)) != 3:
            return None
        for a, b in zip(face, face[1:] + face[:1]):
            owners[tuple(sorted((a, b)))].append(index)
    if any(len(group) not in (2, 3) for group in owners.values()):
        return None
    boundary = {edge for edge, group in owners.items() if len(group) == 3}
    if not boundary:
        return None

    parent = list(range(len(triangles)))

    def root(index):
        while index != parent[index]:
            parent[index] = parent[parent[index]]
            index = parent[index]
        return index

    for group in owners.values():
        if len(group) == 2:
            a, b = group
            parent[root(b)] = root(a)
    parts = defaultdict(list)
    for index, face in enumerate(triangles):
        parts[root(index)].append(face)
    if len(parts) != 2:
        return None
    a, b = parts.values()
    closed_a, closed_b = _closed(a), _closed(b)
    if closed_a == closed_b:
        return None
    shell, sheet = (a, b) if closed_a else (b, a)

    count = defaultdict(int)
    for face in sheet:
        for a, b in zip(face, face[1:] + face[:1]):
            count[tuple(sorted((a, b)))] += 1
    if any(n not in (1, 2) for n in count.values()) or {e for e, n in count.items() if n == 1} != boundary:
        return None
    origin, b, c = sheet[0]
    normal = cross(sub(b, origin), sub(c, origin))
    magnitude = norm(normal)
    if magnitude <= 1e-12:
        return None
    for a, b, c in sheet:
        if norm(cross(sub(b, a), sub(c, a))) <= 1e-12:
            return None
        if any(abs(dot(normal, sub(p, origin))) > 1e-6*magnitude for p in (a, b, c)):
            return None
    return shell, sheet
