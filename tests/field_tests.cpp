#include "ou/cross_field.hpp"
#include <algorithm>
#include <cmath>
#include <iostream>
#include <stdexcept>
namespace {
double dot(ou::Vec3 a,ou::Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
void check(bool p,const char*s){if(!p)throw std::runtime_error(s);}
void orthogonal(const ou::CrossField& field){for(auto s:field.samples){check(std::abs(dot(s.u,s.normal))<1e-10,"u tangency");check(std::abs(dot(s.v,s.normal))<1e-10,"v tangency");check(std::abs(dot(s.u,s.v))<1e-10,"orthogonal directions");check(std::abs(dot(s.u,s.u)-1)<1e-10,"unit u");check(std::abs(dot(s.v,s.v)-1)<1e-10,"unit v");}}
}
int main(){try{
 ou::TriMesh plane{{{0,0,0},{1,0,0},{1,1,0},{0,1,0}},{{0,1,2},{0,2,3}}};
 auto a=ou::solve_cross_field(plane);orthogonal(a);check(a.report.mean_mismatch_degrees<1e-10,"planar consistency");
 auto b=ou::solve_cross_field(plane,{{0,1,0},120,.03});orthogonal(b);
 for(std::size_t i=0;i<a.samples.size();++i)check(std::max(std::abs(dot(a.samples[i].u,b.samples[i].u)),std::abs(dot(a.samples[i].u,b.samples[i].v)))>1-1e-10,"quarter-turn equivalence");
 ou::TriMesh tetra{{{1,1,1},{-1,-1,1},{-1,1,-1},{1,-1,-1}},{{0,2,1},{0,1,3},{0,3,2},{1,2,3}}};
 auto curved=ou::solve_cross_field(tetra,{{1,.2,.4},120,.03});orthogonal(curved);check(curved.report.final_energy<=curved.report.initial_energy+1e-10,"energy non-increase");
 // Rigid rotation (x,y,z)->(z,x,y) must rotate the same physical cross field.
 auto rotated=tetra;for(auto& p:rotated.vertices)p={p.z,p.x,p.y};
 auto rotated_field=ou::solve_cross_field(rotated,{{.4,1,.2},120,.03});
 for(std::size_t i=0;i<curved.samples.size();++i){auto u=curved.samples[i].u;u={u.z,u.x,u.y};check(std::max(std::abs(dot(u,rotated_field.samples[i].u)),std::abs(dot(u,rotated_field.samples[i].v)))>1-1e-9,"rigid rotation covariance");}
 ou::TriMesh bend;
 for(int z=-10;z<=10;++z)for(int y:{0,1})
  bend.vertices.push_back({.027*z*z,double(y),double(z)});
 for(std::size_t i=0;i+3<bend.vertices.size();i+=2){
  bend.faces.push_back({i,i+2,i+3});
  bend.faces.push_back({i,i+3,i+1});
 }
 const auto guide=ou::estimate_longitudinal_guide(bend,{0,1,0});
 const auto low=guide.direction_at({0,0,-7}),high=guide.direction_at({0,0,7});
 check(std::abs(guide.axis.z)>.99,"elongated source automatically selects its longitudinal axis");
 check(low.x*low.z<-.17&&high.x*high.z>.17,"inferred guide follows both sides of a bend");
 auto guided=ou::solve_cross_field(bend,{guide.axis,120,.12,&guide});
 orthogonal(guided);
 bool rejected=false;try{(void)ou::solve_cross_field(plane,{{0,0,0},120,.03});}catch(const std::exception&){rejected=true;}check(rejected,"reject zero guide axis");
 auto flipped=plane;std::swap(flipped.faces[1][0],flipped.faces[1][1]);rejected=false;try{(void)ou::solve_cross_field(flipped);}catch(const std::exception&){rejected=true;}check(rejected,"reject inconsistent orientation");
 std::cout<<"PASS: tangent orthonormal crosses, planar compatibility, quarter-turn symmetry, curved energy, rigid rotation covariance, input validation\n";
}catch(const std::exception&e){std::cerr<<"FAIL: "<<e.what()<<'\n';return 1;}}
