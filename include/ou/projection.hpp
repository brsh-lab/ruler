#pragma once
#include "ou/remesh.hpp"
#include <memory>
#include <optional>
namespace ou {
struct SurfaceHit {Vec3 point,normal;std::size_t triangle{};double distance_mm{};};
class SourceSurface {
 public:
 explicit SourceSurface(const TriMesh&,bool build_adjacency=false);
 ~SourceSurface();
 SourceSurface(SourceSurface&&) noexcept;
 SourceSurface& operator=(SourceSurface&&) noexcept;
 Vec3 project_to_triangle(Vec3 point,std::size_t triangle) const;
 SurfaceHit nearest(Vec3 point,Vec3 reference_normal={0,0,0},double minimum_normal_dot=-1) const;
 // Search only the seed and triangles within the given shared-edge distance.
 SurfaceHit nearest_local(Vec3 point,std::size_t seed,Vec3 reference_normal,
                          double minimum_normal_dot,unsigned rings=3) const;
 // Take three tangential steps, updating the source triangle and normal after each.
 std::optional<SurfaceHit> walk_local(const SurfaceHit& seed, Vec3 displacement) const;
 private:
 struct Impl;std::unique_ptr<Impl> impl;
};
}
