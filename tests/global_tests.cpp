#include "ou/global_remesh.hpp"
#include <iostream>
#include <cmath>
#include <algorithm>
#include <stdexcept>
void check(bool p,const char*s){if(!p)throw std::runtime_error(s);}
int main(int argc,char**argv){try{check(argc==2,"cube fixture required");auto cube=ou::read_obj(argv[1]);ou::TriMesh tri;tri.vertices=cube.vertices;for(auto f:cube.faces){tri.faces.push_back({f[0],f[1],f[2]});tri.faces.push_back({f[0],f[2],f[3]});}
 ou::SourceSurface bvh(tri);auto hit=bvh.nearest({0,0,20});check(std::abs(hit.distance_mm-10)<1e-12,"BVH cube nearest distance");check(std::abs(hit.point.z-10)<1e-12,"BVH nearest face");
 auto opposite=bvh.nearest({0,0,20},{0,0,-1},.5);check(std::abs(opposite.point.z+10)<1e-12,"normal constrained projection must choose opposite oriented face");
 // Two equally oriented sheets are closer in space than the target point
 // is to its own sheet. Local projection may move across the shared diagonal.
 ou::TriMesh sheets;
 sheets.vertices={{0,0,0},{1,0,0},{1,1,0},{0,1,0},{0,0,.02},{1,0,.02},{1,1,.02},{0,1,.02}};
 sheets.faces={{0,1,2},{0,2,3},{4,5,6},{4,6,7}};
 ou::SourceSurface local(sheets,true);
 const ou::Vec3 target{.2,.8,.019};
 const auto global_hit=local.nearest(target,{0,0,1},.4);
 const auto anchored_hit=local.nearest_local(target,0,{0,0,1},.4);
 check(global_hit.triangle==3,"global projection should choose the closer parallel sheet");
 check(anchored_hit.triangle==1 && std::abs(anchored_hit.point.z)<1e-12,
       "anchored projection should cross a shared edge and stay on its own sheet");
 const auto sheet_seed=local.nearest_local({.8,.2,0},0,{0,0,1},.4);
 const auto walked=local.walk_local(sheet_seed,{-.6,.6,.02});
 check(walked && walked->triangle==1 && std::abs(walked->point.z)<1e-12,
       "recovery walk must stay on the connected sheet");
 ou::TriMesh bend;
 ou::Vec3 corner{0,0,0};
 for(int strip=0;strip<=3;++strip){
  bend.vertices.push_back(corner);
  bend.vertices.push_back(corner+ou::Vec3{0,1,0});
  const double angle=strip*40*std::acos(-1.)/180;
  corner=corner+ou::Vec3{std::cos(angle),0,std::sin(angle)}*(strip==2?.4:.1);
 }
 for(std::size_t first=0;first<6;first+=2){
  bend.faces.push_back({first,first+2,first+1});
  bend.faces.push_back({first+2,first+3,first+1});
 }
 ou::SourceSurface curved(bend,true);
 const auto bend_seed=curved.nearest_local({.05,.4,0},0,{0,0,1},.4);
 const auto around_bend=curved.walk_local(bend_seed,{.54,0,0});
 check(around_bend && around_bend->triangle>=4 && around_bend->normal.z<.4,
       "updated normals must allow the walk past the original normal cone");
 auto result=ou::global_structured_remesh(tri,{100,2,0,{0,1,0},.25});ou::validate(result.mesh);check(result.report.quads==96,"uniform shared cube blocks must contain 96 quads");check(result.report.vertices==98,"closed cube grid must share all block boundaries");check(result.report.projection_limited_vertices==0,"cube projection should complete");check(result.report.invalid_triangles==0,"cube should not invert");check(result.report.sampled_max_distance_mm<1e-10,"cube surface geometry must be exact");check(result.report.regular_vertices>80,"most atlas vertices must be regular");
 for(auto p:result.mesh.vertices)check(std::abs(std::max({std::abs(p.x),std::abs(p.y),std::abs(p.z)})-10)<1e-10,"cube vertices lie on original surface");
 auto small=tri;
 for(auto& point:small.vertices)point=point*.1;
 ou::GlobalOptions sized{100,2,0,{0,1,0},.25};
 sized.scale_aware=true;
 const auto small_result=ou::global_structured_remesh(small,sized);
 check(std::abs(small_result.report.source_span_mm-2)<1e-12,"scaled cube span");
 check(std::abs(small_result.report.effective_fit_tolerance_mm-.01)<1e-12,
       "a small part must get a tighter absolute error budget");
 bool rejected=false;try{(void)bvh.nearest({0,0,0},{0,0,0},.2);}catch(const std::exception&){rejected=true;}check(rejected,"normal constraint requires valid direction");
 std::cout<<"PASS: source BVH, constrained projection, shared atlas boundary topology, exact closed cube, regular vertices, no inversions\n";
 }catch(const std::exception&e){std::cerr<<"FAIL: "<<e.what()<<'\n';return 1;}}
