#include "ou/nurbs_bounds.hpp"
#include "ou/intersections.hpp"
#include "nurbs_projection.hpp"
#include <cmath>
#include <algorithm>
#include <stdexcept>
namespace ou {namespace {
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}double norm(Vec3 a){return std::sqrt(dot(a,a));}
std::array<BezierPatch,2> split(const BezierPatch&p,bool u){std::array<BezierPatch,2>r;for(int row=0;row<4;++row){auto ix=[&](int c){return u?4*row+c:4*c+row;};Vec3 a=p.control[ix(0)],b=p.control[ix(1)],c=p.control[ix(2)],d=p.control[ix(3)],e=(a+b)/2,f=(b+c)/2,g=(c+d)/2,h=(e+f)/2,i=(f+g)/2,j=(h+i)/2;Vec3 lo[4]={a,e,h,j},hi[4]={j,i,g,d};for(int k=0;k<4;++k){r[0].control[ix(k)]=lo[k];r[1].control[ix(k)]=hi[k];}}return r;}
}
NurbsCoverage verify_nurbs_distance(const TriMesh&source,const PatchNetwork&network,double tol,std::size_t budget,unsigned depth_limit){
 if(!std::isfinite(tol)||tol<=1e-8||!budget||depth_limit>18)throw std::runtime_error("Invalid NURBS coverage options");constexpr unsigned steps=4;auto proxy=triangulated(tessellate(network,steps));SourceSurface proxy_bvh(proxy),source_bvh(source);NurbsCoverage result;
 // Pair each point on a patch with the same parameters on the proxy. Add the
 // seam bound because tessellation shares boundary vertices between patches.
 // At a corner shared by a vertex fan, a point may cross several seams.
 const double seam_error=check_seams(network).max_boundary_gap_bound_mm*network.patches.size();
 const double proxy_error=tessellation_bound(network,steps)+seam_error;
 struct Parameter {double u,v,distance;};
 auto refine=[](const BezierPatch& patch,Vec3 point,Parameter start){
  auto [u,v,unused]=start;
  (void)unused;
  double best=norm(evaluate(patch,u,v).point-point);
  for(int i=0;i<6;++i){
   const auto jet=evaluate(patch,u,v);
   const auto residual=point-jet.point;
   const double a=dot(jet.du,jet.du),b=dot(jet.du,jet.dv),c=dot(jet.dv,jet.dv),det=a*c-b*b;
   if(det<1e-24)break;
   const double g=dot(jet.du,residual),h=dot(jet.dv,residual);
   const double du=(c*g-b*h)/det,dv=(a*h-b*g)/det;
   bool accepted=false;
   for(double t:{1.,.5,.25,.125}){
    const double nu=std::clamp(u+t*du,0.,1.),nv=std::clamp(v+t*dv,0.,1.);
    const double d=norm(evaluate(patch,nu,nv).point-point);
    if(d<best){u=nu;v=nv;best=d;accepted=true;break;}
   }
   if(!accepted)break;
  }
  return Parameter{u,v,best};
 };
 struct Hessian {double uu{},uv{},vv{};};
 std::vector<Hessian> derivatives;
 for(const auto& patch:network.patches){
  Hessian H;
  const auto& p=patch.control;
  for(int v=0;v<4;++v)for(int u=0;u<4;++u){
   const int i=4*v+u;
   if(u<2)H.uu=std::max(H.uu,6*norm(p[i+2]-p[i+1]*2+p[i]));
   if(v<2)H.vv=std::max(H.vv,6*norm(p[i+8]-p[i+4]*2+p[i]));
   if(u<3&&v<3)H.uv=std::max(H.uv,9*norm(p[i+5]-p[i+4]-p[i+1]+p[i]));
  }
  derivatives.push_back(H);
 }
 struct Tri {Vec3 a,b,c;unsigned depth;};
 auto& forward=result.source_to_nurbs;
 // A single source point outside tolerance disproves coverage. Check the
 // vertices first so one hard triangle cannot exhaust the entire search.
 for(auto point:source.vertices){
  if(forward.queries>=budget)break;
  const double lower=proxy_bvh.nearest(point).distance_mm-proxy_error;
  ++forward.queries;
  if(lower>tol+1e-8){
   ++forward.violations;
   forward.largest_witness_mm=std::max(forward.largest_witness_mm,lower);
  }
 }
 if(forward.violations==0)for(auto face:source.faces){
  std::vector<Tri> todo{{source.vertices[face[0]],source.vertices[face[1]],source.vertices[face[2]],0}};
  auto& report=forward;
  while(!todo.empty()){
   if(report.queries>=budget){report.unresolved+=todo.size();break;}
   const auto t=todo.back();todo.pop_back();
   // Split the longest edge first. CAD tessellations may have very long
   // slivers, for which four-way subdivision repeatedly covers the same span.
   const auto ab=t.b-t.a,bc=t.c-t.b,ca=t.a-t.c;
   std::array<Vec3,3> vertices{t.a,t.b,t.c};
   const std::array<double,3> lengths{dot(ab,ab),dot(bc,bc),dot(ca,ca)};
   const auto longest=std::max_element(lengths.begin(),lengths.end())-lengths.begin();
   const auto a=vertices[longest],b=vertices[(longest+1)%3],c=vertices[(longest+2)%3];
   const auto midpoint=(a+b)/2;
   const auto centroid=(a+b+c)/3;
   const auto radius=[&](Vec3 center){
    return std::max({norm(a-center),norm(b-center),norm(c-center)});
   };
   const auto center=radius(midpoint)<radius(centroid)?midpoint:centroid;
   const auto hit=proxy_bvh.nearest(center);
   ++report.queries;
   const double lower=hit.distance_mm-proxy_error;
   if(lower>tol+1e-8){
    ++report.violations;
    report.largest_witness_mm=std::max(report.largest_witness_mm,lower);
    break;
   }
   const auto [patch,u0,v0]=patch_coordinate(proxy,hit,steps);
   const auto parameter=refine(network.patches[patch],center,{u0,v0,0});
   double upper=parameter.distance+radius(center);
   if(upper>=tol-1e-8){
    const auto& surface=network.patches[patch];
    const auto a=refine(surface,t.a,parameter),b=refine(surface,t.b,parameter),c=refine(surface,t.c,parameter);
    const double u=std::max({a.u,b.u,c.u})-std::min({a.u,b.u,c.u});
    const double v=std::max({a.v,b.v,c.v})-std::min({a.v,b.v,c.v});
    const auto H=derivatives[patch];
    // Map the triangle barycentrically into one patch. The vertex residuals
    // bound the affine error, and Taylor's remainder bounds the curved error.
    const double error=std::max({a.distance,b.distance,c.distance})+
                       .5*(H.uu*u*u+2*H.uv*u*v+H.vv*v*v);
    upper=std::min(upper,error);
   }
   if(upper<tol-1e-8){
    ++report.covered;
    report.largest_accepted_upper_bound_mm=std::max(report.largest_accepted_upper_bound_mm,upper);
   }else if(t.depth>=2*depth_limit){
    ++report.unresolved;
   }else{
    todo.push_back({a,midpoint,c,t.depth+1});
    todo.push_back({midpoint,b,c,t.depth+1});
   }
  }
  if(report.violations)break;
 }
 struct Cell{BezierPatch p;unsigned depth;};for(auto patch:network.patches){std::vector<Cell>todo{{patch,0}};while(!todo.empty()){auto&report=result.nurbs_to_source;if(report.queries>=budget){report.unresolved+=todo.size();break;}auto cell=todo.back();todo.pop_back();auto center=evaluate(cell.p,.5,.5).point;double d=source_bvh.nearest(center).distance_mm,r=0;for(auto cp:cell.p.control)r=std::max(r,norm(cp-center));++report.queries;report.largest_witness_mm=std::max(report.largest_witness_mm,d);if(d>tol+1e-8){++report.violations;todo.clear();}else if(d+r<tol-1e-8){++report.covered;report.largest_accepted_upper_bound_mm=std::max(report.largest_accepted_upper_bound_mm,d+r);}else if(cell.depth>=depth_limit){++report.unresolved;}else{for(auto a:split(cell.p,true))for(auto b:split(a,false))todo.push_back({b,cell.depth+1});}}}
 return result;
}
}
