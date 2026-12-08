#!/usr/bin/env python3
"""Measure uninterrupted edge rows in quadrangulations of the same input."""
import argparse
import json
from collections import defaultdict
from pathlib import Path

from check_remesh import obj


def edge(a, b):
    return (a, b) if a < b else (b, a)


def flow_metrics(path):
    points, faces = obj(path)
    neighbors = defaultdict(set)
    adjacent = defaultdict(set)
    edge_uses = defaultdict(int)
    for face in faces:
        if len(face) != 4 or len(set(face)) != 4 or any(i < 0 or i >= len(points) for i in face):
            raise ValueError(f'{path}: expected four distinct vertex indices per face')
        for i, center in enumerate(face):
            a, b = face[i - 1], face[(i + 1) % 4]
            neighbors[center].update((a, b))
            adjacent[center].add(edge(a, b))
            edge_uses[edge(center, b)] += 1
    if not edge_uses:
        raise ValueError(f'{path}: no quad edges')

    # A row may continue through the opposite edge at an ordinary valence-four
    # vertex. A pole or a boundary ends the row. Cyclic rows are retained.
    boundary = {point for e, uses in edge_uses.items() if uses != 2 for point in e}
    connections = defaultdict(list)
    regular = 0
    for point, ring in neighbors.items():
        if len(ring) != 4 or len(adjacent[point]) != 4 or point in boundary:
            continue
        regular += 1
        for a in ring:
            for b in ring:
                if a < b and edge(a, b) not in adjacent[point]:
                    first, second = edge(point, a), edge(point, b)
                    connections[first].append(second)
                    connections[second].append(first)

    seen = set()
    lengths = []
    for start in edge_uses:
        if start in seen:
            continue
        stack = [start]
        seen.add(start)
        size = 0
        while stack:
            current = stack.pop()
            size += 1
            for neighbor in connections[current]:
                if neighbor not in seen:
                    seen.add(neighbor)
                    stack.append(neighbor)
        lengths.append(size)

    lengths.sort()
    count = len(edge_uses)
    return {
        'quads': len(faces),
        'vertices_used': len(neighbors),
        'non_regular_vertices': len(neighbors) - regular,
        'edges_in_rows_at_least_16_percent': round(100 * sum(n for n in lengths if n >= 16) / count, 1),
        'median_row_edges': lengths[(len(lengths) - 1) // 2],
        'longest_row_edges': lengths[-1],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('obj', nargs='+', type=Path)
    args = parser.parse_args()
    print(json.dumps({str(path): flow_metrics(path) for path in args.obj}, indent=2))


if __name__ == '__main__':
    main()
