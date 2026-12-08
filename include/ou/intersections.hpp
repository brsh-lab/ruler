#pragma once
#include "ou/remesh.hpp"
#include <memory>
namespace ou {
struct IntersectionReport {std::size_t candidate_pairs{},intersecting_pairs{},skipped_vertex_adjacent_pairs{};std::vector<std::array<std::size_t,2>> examples;std::vector<std::size_t> intersecting_faces;};
// Floating point diagnostic. Triangle pairs sharing mesh vertices are excluded.
IntersectionReport nonadjacent_intersections(const TriMesh&,double tolerance_mm=1e-8);
// Checks the swept triangles of a single vertex move against stationary
// triangles. Existing conflicts may persist, but new nonadjacent ones are rejected.
class MeshMoveGuard {
 public:
 explicit MeshMoveGuard(Mesh&);
 ~MeshMoveGuard();
 // With require_reduction, commit only if at least one existing pair is resolved.
 bool try_move(std::size_t vertex, Vec3 point, bool require_reduction=false);
 private:
 struct Impl;
 std::unique_ptr<Impl> impl;
};
TriMesh triangulated(const Mesh&);
}
