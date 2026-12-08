#include "ou/distance_bounds.hpp"
#include <iostream>
#include <cmath>
#include <stdexcept>
void check(bool b,const char*s){if(!b)throw std::runtime_error(s);}
int main(){try{ou::TriMesh a{{{0,0,0},{2,0,0},{2,2,0},{0,2,0}},{{0,1,2},{0,2,3}}};auto b=a;for(auto&p:b.vertices)p.z=.1;auto good=ou::directed_distance_bound(a,b,.2);check(good.passed(),"parallel offset within tolerance must be covered");check(good.largest_accepted_upper_bound_mm<.2,"coverage must use upper bound, not just samples");auto bad=b;for(auto&p:bad.vertices)p.z=.3;auto failure=ou::directed_distance_bound(a,bad,.2);check(!failure.passed()&&failure.violation_witnesses>0,"offset outside tolerance must fail");check(std::abs(failure.largest_witness_mm-.3)<1e-12,"known distance");auto limited=ou::directed_distance_bound(a,b,.2,1);check(!limited.passed()&&limited.unresolved_subtriangles>0,"budget exhaustion is never a pass");ou::TriMesh sliver{{{0,0,0},{100,0,0},{98,0.01,0}},{{0,1,2}}};
auto offset=sliver;for(auto& p:offset.vertices)p.z=.1;
auto convex=ou::directed_distance_bound(sliver,offset,.2,1,0);
check(convex.passed(),"one convex target triangle covers the whole source sliver");
std::cout<<"PASS: conservative coverage, known offset violation, explicit unresolved budget\n";}catch(const std::exception&e){std::cerr<<"FAIL: "<<e.what()<<'\n';return 1;}}
