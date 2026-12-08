#pragma once
#include "ou/surface.hpp"
#include <array>
#include <cstdint>
namespace ou {
using Triangle = std::array<std::size_t,3>;
struct TriMesh { std::vector<Vec3> vertices; std::vector<Triangle> faces; };
struct LongitudinalGuide;
struct RemeshOptions { std::size_t target_quads=3000; double plane_tolerance_mm=0.25; double field_alignment_weight=0; Vec3 guide_axis{0,1,0}; bool protect_sharp_features=false; const LongitudinalGuide* guide_curve=nullptr; };
struct RemeshReport {
    std::size_t input_triangles{},reduced_triangles{},paired_triangles{},unpaired_triangles{},collapses{},output_quads{};
    bool target_reached{};
    double elapsed_seconds{};
};
TriMesh read_binary_stl(const std::filesystem::path& path);
Mesh quad_remesh(TriMesh mesh,const RemeshOptions& options,RemeshReport& report);
void write_tri_stl(const Mesh& mesh,const std::filesystem::path& path);
}
