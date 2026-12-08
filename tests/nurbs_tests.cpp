#include "ou/nurbs.hpp"
#include "ou/nurbs_bounds.hpp"
#include "ou/intersections.hpp"
#include <algorithm>
#include <filesystem>
#include <cmath>
#include <iostream>
#include <stdexcept>
void require(bool a,const char*s){if(!a)throw std::runtime_error(s);}
double length(ou::Vec3 p){return std::sqrt(p.x*p.x+p.y*p.y+p.z*p.z);}
int main(int argc,char**argv){try{require(argc==2||argc==3,"cube fixture required");ou::BezierPatch plane;for(int j=0;j<4;++j)for(int i=0;i<4;++i)plane.control[4*j+i]={i/3.,j/3.,0};auto v=ou::evaluate(plane,.23,.71);require(length(v.point-ou::Vec3{.23,.71,0})<1e-12,"planar interpolation");require(length(v.du-ou::Vec3{1,0,0})<1e-12,"analytic u derivative");require(length(v.dv-ou::Vec3{0,1,0})<1e-12,"analytic v derivative");auto cube=ou::read_obj(argv[1]);auto interpolated=ou::interpolating_limit_cage(cube,32);auto interpolimit=ou::limit_positions(interpolated);for(std::size_t i=0;i<cube.vertices.size();++i)require(length(interpolimit[i]-cube.vertices[i])<1e-7,"inverse limit solves vertex targets");auto n=ou::fit_limit_patches(cube);require(n.patches.size()==6,"six cube patches");auto seam=ou::check_seams(n);require(seam.max_gap_mm<1e-10,"shared cubic boundaries");auto limits=ou::limit_positions(cube);for(std::size_t f=0;f<cube.faces.size();++f)require(length(ou::evaluate(n.patches[f],0,0).point-limits[cube.faces[f][0]])<1e-10,"limit corner interpolation");auto moved=cube;for(auto&p:moved.vertices)p=p*2+ou::Vec3{7,-4,3};auto b=ou::fit_limit_patches(moved);for(std::size_t f=0;f<n.patches.size();++f)for(int i=0;i<16;++i)require(length(b.patches[f].control[i]-(n.patches[f].control[i]*2+ou::Vec3{7,-4,3}))<1e-10,"patch affine covariance");auto tess=ou::tessellate(n,4);require(tess.faces.size()==96&&tess.vertices.size()==98,"shared tessellation topology");auto e1=ou::tessellation_bound(n,1),e4=ou::tessellation_bound(n,4),e8=ou::tessellation_bound(n,8);require(e8<e4&&e4<e1,"conservative chord bound tightens");
 // Compare continuous patch points to matching triangulation coordinates within the bound.
 auto p=n.patches[0];for(int j=0;j<50;++j)for(int i=0;i<50;++i){double u=(i+.37)/50,vv=(j+.29)/50;int x=int(u*4),y=int(vv*4);double a=u*4-x,c=vv*4-y;auto v00=ou::evaluate(p,x/4.,y/4.).point,v10=ou::evaluate(p,(x+1)/4.,y/4.).point,v11=ou::evaluate(p,(x+1)/4.,(y+1)/4.).point,v01=ou::evaluate(p,x/4.,(y+1)/4.).point;auto tri=a>=c?v00*(1-a)+v10*(a-c)+v11*c:v00*(1-c)+v11*a+v01*(c-a);require(length(ou::evaluate(p,u,vv).point-tri)<=e4,"chord bound covers interior");}
 auto optimized=n;ou::optimize_seam_planes(optimized,8);require(ou::check_seams(optimized).max_gap_mm<1e-10,"optimization preserves C0");require(ou::check_patch_regularity(n).passed(),"continuous Jacobian positive on rounded cube");auto source=ou::triangulated(ou::tessellate(n,16));auto coverage=ou::verify_nurbs_distance(source,n,.15,500000,10);require(coverage.passed(),"continuous surface coverage against fine cube reference");
 auto exhausted=ou::verify_nurbs_distance(source,n,.15,1,10);
 require(!exhausted.passed()&&exhausted.source_to_nurbs.unresolved>0,
         "exhausted coverage budget must never pass as a tolerance certificate");
 auto far=n;for(auto&patch:far.patches)for(auto&cp:patch.control)cp.x+=100;auto failed=ou::verify_nurbs_distance(source,far,.15,1000,2);require(!failed.passed()&&failed.nurbs_to_source.violations>0,"translated surface rejected");auto step=argc==3?std::filesystem::path(argv[2]):std::filesystem::temp_directory_path()/"ou_surface_nurbs_test.step";std::filesystem::remove(step);ou::write_step(n,step);require(std::filesystem::file_size(step)>1000,"STEP written");
 // A regular periodic cage tests bicubic continuity and prevents packing a chart around itself.
 constexpr int cells=8;
 auto id=[](int u,int v){return std::size_t((v%cells)*cells+u%cells);};
 ou::Mesh torus;
 const double pi=std::acos(-1.);
 for(int v=0;v<cells;++v)for(int u=0;u<cells;++u){
  const double longitude=2*pi*u/cells,latitude=2*pi*v/cells;
  const double radius=9+3*std::cos(latitude);
  torus.vertices.push_back({radius*std::cos(longitude),radius*std::sin(longitude),3*std::sin(latitude)});
 }
 for(int block_y=0;block_y<cells;block_y+=2)for(int block_x=0;block_x<cells;block_x+=2)
  for(int j=0;j<2;++j)for(int i=0;i<2;++i){
   const int x=block_x+i,y=block_y+j;
   torus.faces.push_back({id(x,y),id(x+1,y),id(x+1,y+1),id(x,y+1)});
  }
 auto regular=ou::fit_limit_patches(torus);
 const auto original=regular.patches[0];
 ou::optimize_seam_planes(regular,8,true,true);
 for(int j=0;j<16;++j)require(length(regular.patches[0].control[j]-original.control[j])==0,
                              "regular patch must stay unchanged");
 auto regular_report=ou::check_seams(regular);
 require(regular_report.regular_seams==2*torus.faces.size()&&regular_report.max_normal_angle_degrees<1e-5,
         "regular bicubic seams maintain normal continuity");
 const auto& left=regular.patches[0].control;
 const auto& right=regular.patches[1].control;
 for(int j=0;j<4;++j){
  const int k=4*j;
  const auto left_second=left[k+3]-left[k+2]*2+left[k+1];
  const auto right_second=right[k+2]-right[k+1]*2+right[k];
  require(length(left_second-right_second)<1e-9,"regular bicubic cross-edge second derivative");
 }
 auto packed=step;
 packed.replace_extension(".packed.step");
 std::filesystem::remove(packed);
 require(ou::write_packed_step(regular,packed)<torus.faces.size()/4,"regular blocks must be packed");
 std::reverse(torus.faces.begin(),torus.faces.end());
 for(std::size_t i=0;i<torus.faces.size();++i){
  auto& face=torus.faces[i];
  std::rotate(face.begin(),face.begin()+i%4,face.end());
 }
 auto arbitrary=ou::fit_limit_patches(torus);
 auto per_quad=step;
 per_quad.replace_extension(".per-quad-packed.step");
 std::filesystem::remove(per_quad);
 require(ou::write_packed_step(arbitrary,per_quad,1)<torus.faces.size()/4,
         "packing individual quads must recover the periodic chart");
 std::cout<<"PASS: bicubic evaluation/derivatives, limit corners, C0 seams, affine covariance, shared topology, conservative chord bound\n";
}catch(const std::exception&e){std::cerr<<"FAIL: "<<e.what()<<'\n';return 1;}}
