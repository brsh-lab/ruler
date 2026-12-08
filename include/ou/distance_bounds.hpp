#pragma once
#include "ou/projection.hpp"
namespace ou {
struct DistanceViolation {Vec3 point;std::size_t triangle;double distance_mm;};
struct DirectedBound {
 std::size_t queries{},covered_subtriangles{},violation_witnesses{},unresolved_subtriangles{};
 double largest_witness_mm{},largest_accepted_upper_bound_mm{};
 std::vector<DistanceViolation> violations;
 bool passed()const{return violation_witnesses==0&&unresolved_subtriangles==0;}
};
// Conservative adaptive 1-Lipschitz distance bound for finite triangle surfaces.
// Floating point margin is used; a query/depth budget exhaustion is NOT a pass.
DirectedBound directed_distance_bound(const TriMesh& from,const TriMesh& to,double tolerance_mm,std::size_t query_budget=2000000,unsigned max_depth=12);
}
