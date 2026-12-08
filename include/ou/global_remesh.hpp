#pragma once
#include "ou/projection.hpp"
#include <stdexcept>
namespace ou {
struct AtlasFaceBudgetExceeded : std::runtime_error {
 using std::runtime_error::runtime_error;
};
struct GlobalOptions {std::size_t target_quads=6000;unsigned cells_per_block=4,relax_sweeps=10;Vec3 guide_axis{0,1,0};double plane_tolerance_mm=.25,surface_tolerance_mm=.25;double minimum_corner_jacobian=.375,corner_quality_weight=12.;bool local_projection=false,scale_aware=false,follow_flow=true;};
struct GlobalReport {
 std::size_t macro_quads{},quads{},vertices{},regular_vertices{},projection_limited_vertices{},invalid_triangles{},collision_rejected_moves{},initial_intersections{},repair_moves{},remaining_intersections{};
 std::size_t recovery_quads_initial{},recovery_quads_cleared{},recovery_quads_remaining{},recovery_trials_rejected{};
 std::size_t macro_rotations{},flow_samples{},flow_kink_samples{},axis_samples{};
 Vec3 guide_axis{};
 double flow_p95_degrees{},axis_p95_degrees{};
 double source_span_mm{},effective_fit_tolerance_mm{};
 double max_vertex_distance_mm{},sampled_max_distance_mm{},sampled_rms_distance_mm{},min_angle_degrees{},max_angle_degrees{},max_edge_aspect{},seconds{};
};
struct GlobalResult {Mesh mesh;GlobalReport report;};
GlobalResult global_structured_remesh(const TriMesh&,const GlobalOptions& options={},
                                     const Mesh* input_cage=nullptr);
}
