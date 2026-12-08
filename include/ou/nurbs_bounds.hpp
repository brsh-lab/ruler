#pragma once
#include "ou/nurbs.hpp"
#include "ou/remesh.hpp"
namespace ou {
struct SurfaceCoverage {std::size_t queries{},covered{},violations{},unresolved{};double largest_accepted_upper_bound_mm{},largest_witness_mm{};bool passed()const{return !violations&&!unresolved;}};
struct NurbsCoverage {SurfaceCoverage source_to_nurbs,nurbs_to_source;bool passed()const{return source_to_nurbs.passed()&&nurbs_to_source.passed();}};
NurbsCoverage verify_nurbs_distance(const TriMesh&,const PatchNetwork&,double tolerance_mm,std::size_t query_budget=3000000,unsigned max_depth=12);
}
