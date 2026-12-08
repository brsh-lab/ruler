#pragma once
#include "ou/remesh.hpp"
#include <array>
namespace ou {
struct FieldSample { Vec3 center,normal,u,v; };
struct LongitudinalGuide {
 Vec3 axis, origin;
 double first{}, spacing{};
 std::vector<Vec3> tangents;
 Vec3 direction_at(Vec3 point) const;
};
LongitudinalGuide estimate_longitudinal_guide(const TriMesh&,Vec3 fallback_axis);

struct FieldOptions { Vec3 guide_axis{1,0,0}; unsigned sweeps=120; double guide_weight=0.03; const LongitudinalGuide* curve=nullptr; };
struct FieldReport { double initial_energy{},final_energy{},mean_mismatch_degrees{},p95_mismatch_degrees{};std::size_t faces{},interior_edges{};unsigned sweeps{}; };
struct CrossField { std::vector<FieldSample> samples;FieldReport report; };
// Diagnostic tangent cross field only. No global UV map or quad extraction yet.
CrossField solve_cross_field(const TriMesh&,const FieldOptions& options={});
}
