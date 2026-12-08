#pragma once

#include "ou/projection.hpp"
#include <algorithm>

namespace ou {

struct PatchCoordinate {
    std::size_t patch;
    double u, v;
};

// The proxy keeps two triangles per parameter cell in tessellate() order.
inline PatchCoordinate patch_coordinate(const TriMesh& proxy, const SurfaceHit& hit,
                                       unsigned steps) {
    const auto face = proxy.faces[hit.triangle];
    const auto a = proxy.vertices[face[0]];
    const auto e = proxy.vertices[face[1]] - a;
    const auto g = proxy.vertices[face[2]] - a;
    const auto h = hit.point - a;
    auto dot = [](Vec3 p, Vec3 q) { return p.x*q.x + p.y*q.y + p.z*q.z; };
    const auto ee = dot(e,e), eg = dot(e,g), gg = dot(g,g);
    const auto eh = dot(e,h), gh = dot(g,h);
    const auto determinant = ee*gg - eg*eg;
    const auto x = determinant > 1e-24 ? (gg*eh - eg*gh)/determinant : 0;
    const auto y = determinant > 1e-24 ? (ee*gh - eg*eh)/determinant : 0;
    const auto quad = hit.triangle/2;
    const auto cell = quad%(steps*steps);
    const bool first = hit.triangle%2 == 0;
    return {quad/(steps*steps),
            std::clamp((cell%steps + (first ? x+y : x))/steps, 0., 1.),
            std::clamp((cell/steps + (first ? y : x+y))/steps, 0., 1.)};
}
}
