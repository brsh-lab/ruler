#pragma once
#include "ou/surface.hpp"
namespace ou {
// Polynomial bicubic Bezier is a NURBS with all weights one and clamped knots.
struct BezierPatch {std::array<Vec3,16> control;}; // index 4*v+u
struct PatchNetwork {Mesh cage;std::vector<BezierPatch> patches;};
struct PatchJet {Vec3 point,du,dv;};
struct RegularityReport {std::size_t certified_cells{},unresolved_cells{};bool passed()const{return !unresolved_cells;}};
RegularityReport check_patch_regularity(const PatchNetwork&,unsigned max_depth=6);
struct SeamReport {double max_gap_mm{},max_boundary_gap_bound_mm{},max_normal_angle_degrees{};std::size_t degenerate_normal_samples{},regular_seams{},extraordinary_seams{};
 double regular_max_normal_angle_degrees{},extraordinary_max_normal_angle_degrees{};};
PatchJet evaluate(const BezierPatch&,double u,double v);
Mesh interpolating_limit_cage(const Mesh&,unsigned iterations=16,bool clamp=false);
PatchNetwork fit_limit_patches(const Mesh&);
void optimize_seam_planes(PatchNetwork&,unsigned iterations=8,bool guarded_coons=false,bool preserve_regular=false);
void align_corner_tangent_planes(PatchNetwork&);
SeamReport check_seams(const PatchNetwork&);
Mesh tessellate(const PatchNetwork&,unsigned steps,bool require_closed=true);
// Conservative convex-hull bound to the uniform triangulation, in double arithmetic.
double tessellation_bound(const PatchNetwork&,unsigned power_of_two_steps);
void write_block_step(const PatchNetwork&,const std::filesystem::path&,unsigned block_side);
struct ProfileLayout {std::size_t first{},rows{},columns{};};
std::size_t write_grouped_profile_step(const PatchNetwork&,const std::filesystem::path&,ProfileLayout);
std::size_t write_packed_step(const PatchNetwork&,const std::filesystem::path&,unsigned cells=2);
void write_open_step(const PatchNetwork&,const std::filesystem::path&);
void write_step(const PatchNetwork&,const std::filesystem::path&);
void write_patch_json(const PatchNetwork&,const std::filesystem::path&);
}
