#include "ou/patch.hpp"
#include <iostream>
#include <cmath>
#include <stdexcept>
void check(bool b,const char*s){if(!b)throw std::runtime_error(s);}
int main(){try{
 ou::TriMesh grid;constexpr int n=8;
 for(int j=0;j<=n;++j)for(int i=0;i<=n;++i)grid.vertices.push_back({static_cast<double>(i),static_cast<double>(j),0});
 auto id=[](int i,int j){return static_cast<std::size_t>(j*(n+1)+i);};
 for(int j=0;j<n;++j)for(int i=0;i<n;++i){auto a=id(i,j),b=id(i+1,j),c=id(i+1,j+1),d=id(i,j+1);grid.faces.push_back({a,b,c});grid.faces.push_back({a,c,d});}
 auto patch=ou::structured_patch(grid,{{4,4,0},40,1,{0,1,0}});
 check(patch.mesh.faces.size()==64,"unit plane must give exactly 8x8 quads");
 check(patch.mesh.vertices.size()==81,"regular 8x8 grid must have 81 vertices");
 check(patch.report.boundary_edges==32,"regular patch boundary count");
 check(patch.report.lift_conflicts==0,"plane must have consistent cross labels");
 for(auto p:patch.mesh.vertices){check(std::abs(p.z)<1e-12,"plane lift must stay on source");check(p.x>=-1e-6&&p.x<=8+1e-6&&p.y>=-1e-6&&p.y<=8+1e-6,"grid cannot leave source patch");}
 auto coarse=ou::structured_patch(grid,{{4,4,0},40,2,{0,1,0}});
 // Anchor may phase-shift cells, but cell count must decrease and topology stays a disk.
 check(coarse.mesh.faces.size()<patch.mesh.faces.size(),"spacing must control density");
 bool failed=false;try{(void)ou::structured_patch(grid,{{4,4,0},1,0,{0,1,0}});}catch(const std::exception&){failed=true;}check(failed,"zero spacing must fail");
 auto warped=grid;for(auto& p:warped.vertices)p.z=.02*p.x*p.y;
 auto curved=ou::structured_patch(warped,{{4,4,.32},40,1,{0,1,0}});
 check(curved.report.quads>20,"warped surface should produce an actual structured patch");
 check(curved.report.lift_conflicts==0,"warped chart label continuity");
 std::cout<<"PASS: exact planar lattice, density control, on-source vertices, disk topology, warped patch, invalid spacing rejection\n";
}catch(const std::exception&e){std::cerr<<"FAIL: "<<e.what()<<'\n';return 1;}}
