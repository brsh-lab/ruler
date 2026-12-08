#pragma once
#include <array>
#include <cstddef>
#include <filesystem>
#include <vector>

namespace ou {
struct Vec3 {
    double x{}, y{}, z{};
    Vec3 operator+(Vec3 p) const { return {x+p.x,y+p.y,z+p.z}; }
    Vec3 operator-(Vec3 p) const { return {x-p.x,y-p.y,z-p.z}; }
    Vec3 operator*(double s) const { return {x*s,y*s,z*s}; }
    Vec3 operator/(double s) const { return *this*(1.0/s); }
};
using Quad = std::array<std::size_t,4>;
struct Mesh {
    std::vector<Vec3> vertices;
    std::vector<Quad> faces;
};
// Version 0.1 accepts closed, consistently oriented manifold quad cages only.
void validate(const Mesh& mesh);
Mesh subdivide(const Mesh& mesh);
Mesh refine(Mesh mesh, unsigned levels, std::size_t max_faces=500000);
std::vector<Vec3> limit_positions(const Mesh& mesh);
Mesh read_obj(const std::filesystem::path& path);
void write_obj(const Mesh& mesh, const std::filesystem::path& path);
}
