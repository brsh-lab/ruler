#pragma once
#include "ou/cross_field.hpp"
namespace ou {
struct PatchOptions { Vec3 seed;double radius_mm=14,spacing_mm=2;Vec3 guide_axis{0,1,0}; };
struct PatchReport {
 std::size_t source_faces{},quads{},vertices{},boundary_edges{},lift_conflicts{};
 double u_gradient_rms{},v_gradient_rms{},max_vertex_projection_residual_mm{};
 unsigned cg_iterations{};
};
struct StructuredPatch { Mesh mesh; PatchReport report; };
// Produces one open chart. Does NOT replace or close the whole input mesh.
StructuredPatch structured_patch(const TriMesh&,const PatchOptions&);
}
