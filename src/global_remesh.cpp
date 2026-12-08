#include "ou/global_remesh.hpp"
#include "ou/cross_field.hpp"
#include "ou/intersections.hpp"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <map>
#include <set>
#include <stdexcept>
#include <tuple>
namespace ou {
namespace {
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double length(Vec3 a){return std::sqrt(dot(a,a));}
Vec3 unit(Vec3 a){double n=length(a);if(n<1e-12)throw std::runtime_error("Degenerate atlas geometry");return a/n;}
using Edge=std::pair<std::size_t,std::size_t>;
// Rotate the shared diagonal of a two-quad region only when it removes
// valence defects and the replacement stays supported by the source.
std::size_t regularize_macro(Mesh& mesh,const SourceSurface& source,double tolerance){
 struct Use {std::size_t face;int corner;};
 std::map<Edge,std::vector<Use>> edges;
 std::vector<int> degree(mesh.vertices.size());
 auto update=[&](std::size_t face,bool add){
  const auto& q=mesh.faces[face];
  for(int j=0;j<4;++j){
   const Edge edge=std::minmax(q[j],q[(j+1)%4]);
   if(add){
    if(edges[edge].empty()){++degree[edge.first];++degree[edge.second];}
    edges[edge].push_back({face,j});
   }else{
    auto& use=edges.at(edge);
    use.erase(std::remove_if(use.begin(),use.end(),[&](Use other){return other.face==face;}),use.end());
    if(use.empty()){edges.erase(edge);--degree[edge.first];--degree[edge.second];}
   }
  }
 };
 for(std::size_t f=0;f<mesh.faces.size();++f)update(f,true);
 auto normal=[&](const Quad& q){
  auto a=mesh.vertices[q[0]],b=mesh.vertices[q[1]],c=mesh.vertices[q[2]],d=mesh.vertices[q[3]];
  const auto n=cross(b-a,c-a)+cross(c-a,d-a);
  return length(n)>1e-12?n/length(n):Vec3{};
 };
 auto defect=[](int n){return (n-4)*(n-4);};
 std::size_t rotations=0;
 for(int pass=0;pass<5;++pass){
  const auto before=rotations;
  std::vector<Edge> candidates;
  for(const auto& item:edges)candidates.push_back(item.first);
  for(auto edge:candidates){
   auto it=edges.find(edge);
   if(it==edges.end()||it->second.size()!=2||degree[edge.first]<=3||degree[edge.second]<=3)continue;
   const auto a=it->second[0],b=it->second[1];
   const Quad f=mesh.faces[a.face],g=mesh.faces[b.face];
   std::array<std::size_t,6> ring{f[(a.corner+1)%4],f[(a.corner+2)%4],f[(a.corner+3)%4],
                                 f[a.corner],g[(b.corner+2)%4],g[(b.corner+3)%4]};
   if(std::set<std::size_t>(ring.begin(),ring.end()).size()!=ring.size())continue;
   auto face_normals=std::array<Vec3,2>{normal(f),normal(g)};
   if(dot(face_normals[0],face_normals[1])<.866025403784)continue;
   const auto reference=unit(face_normals[0]+face_normals[1]);
   auto sample_error=[&](const Quad& q){
    const auto u=mesh.vertices[q[0]],v=mesh.vertices[q[1]],w=mesh.vertices[q[2]],x=mesh.vertices[q[3]];
    return std::max({source.nearest((u+v+w)/3).distance_mm,
                     source.nearest((u+w+x)/3).distance_mm,
                     source.nearest((u+w)/2).distance_mm});
   };
   const double best_error=std::max({tolerance*.5,sample_error(f),sample_error(g)});
   auto suitable=[&](const Quad& q){
    double shortest=1e100,longest=0;
    for(int j=0;j<4;++j){
     const auto point=mesh.vertices[q[j]];
     const auto u=mesh.vertices[q[(j+1)%4]]-point,v=mesh.vertices[q[(j+3)%4]]-point;
     const auto size=length(u),width=length(v);
     if(std::min(size,width)<1e-12||dot(cross(u,v),reference)<.24*size*width)return false;
     shortest=std::min(shortest,size);longest=std::max(longest,size);
    }
    return longest<3.2*shortest&&sample_error(q)<=best_error+1e-8;
   };
   int best_gain=0;
   Quad first{},second{};
   for(int i:{1,2}){
    const auto u=ring[i],v=ring[i+3];
    if(edges.count(std::minmax(u,v)))continue;
    const int gain=defect(degree[edge.first])+defect(degree[edge.second])+defect(degree[u])+defect(degree[v])
         -defect(degree[edge.first]-1)-defect(degree[edge.second]-1)-defect(degree[u]+1)-defect(degree[v]+1);
    if(gain<=best_gain)continue;
    const Quad left{u,ring[i+1],ring[i+2],v};
    const Quad right{v,ring[(i+4)%6],ring[(i+5)%6],u};
    if(!suitable(left)||!suitable(right)||
       source.nearest((mesh.vertices[u]+mesh.vertices[v])/2).distance_mm>best_error)continue;
    first=left;second=right;best_gain=gain;
   }
   if(!best_gain)continue;
   update(a.face,false);update(b.face,false);
   mesh.faces[a.face]=first;mesh.faces[b.face]=second;
   update(a.face,true);update(b.face,true);
   ++rotations;
  }
  if(rotations==before)break;
 }
 return rotations;
}
}
GlobalResult global_structured_remesh(const TriMesh& source,const GlobalOptions&o,
                                    const Mesh* input_cage){
 auto start=std::chrono::steady_clock::now();
 if(o.cells_per_block<2||o.cells_per_block>12||o.target_quads<100||o.target_quads>100000||o.relax_sweeps>100||!std::isfinite(o.surface_tolerance_mm)||o.surface_tolerance_mm<=1e-6||!std::isfinite(o.minimum_corner_jacobian)||o.minimum_corner_jacobian<0||o.minimum_corner_jacobian>1||!std::isfinite(o.corner_quality_weight)||o.corner_quality_weight<0)throw std::runtime_error("Invalid global remesh budget");
 if(source.vertices.empty())throw std::runtime_error("Empty source mesh");
 Vec3 low=source.vertices.front(),high=low;
 for(auto p:source.vertices){
  low={std::min(low.x,p.x),std::min(low.y,p.y),std::min(low.z,p.z)};
  high={std::max(high.x,p.x),std::max(high.y,p.y),std::max(high.z,p.z)};
 }
 const Vec3 bounds=high-low;
 const double span=std::max({bounds.x,bounds.y,bounds.z});
 // The explicit millimetre tolerance is an upper bound. With size adaptation
 // enabled, the coarse and fine fits share a tighter error budget for small parts.
 const double fit_tolerance=o.scale_aware?std::min(o.surface_tolerance_mm,span*.005):
                                          o.surface_tolerance_mm;
 if(!std::isfinite(fit_tolerance)||fit_tolerance<=1e-6)
  throw std::runtime_error("Source extent too small for scale-aware projection");
 std::optional<LongitudinalGuide> guide;
 if(o.follow_flow) guide=estimate_longitudinal_guide(source,o.guide_axis);
 unsigned n=o.cells_per_block;
 RemeshOptions coarse;coarse.target_quads=std::max<std::size_t>(24,o.target_quads/(n*n));coarse.plane_tolerance_mm=o.scale_aware?std::min(o.plane_tolerance_mm,fit_tolerance):o.plane_tolerance_mm;coarse.field_alignment_weight=2.;coarse.guide_axis=guide?guide->axis:o.guide_axis;coarse.guide_curve=guide?&*guide:nullptr;coarse.protect_sharp_features=true;
 RemeshReport coarse_report;auto macro=input_cage?*input_cage:quad_remesh(source,coarse,coarse_report);
 if(macro.faces.size()*n*n>200000)throw AtlasFaceBudgetExceeded("Global atlas face budget exceeded");
 validate(macro);SourceSurface surface(source,true);
 const auto macro_rotations=guide&&!input_cage?regularize_macro(macro,surface,fit_tolerance):0;
 if(macro_rotations) validate(macro);
 std::vector<Vec3> macro_normals(macro.vertices.size());
 for(auto f:macro.faces){auto a=macro.vertices[f[0]],b=macro.vertices[f[1]],c=macro.vertices[f[2]],d=macro.vertices[f[3]];auto normal=cross(b-a,c-a)+cross(c-a,d-a);for(auto v:f)macro_normals[v]=macro_normals[v]+normal;}
 auto reference_normal=[&](Vec3 area_normal,Vec3 point){
  return length(area_normal)>1e-12?unit(area_normal):surface.nearest(point).normal;
 };
 for(std::size_t i=0;i<macro_normals.size();++i)
  macro_normals[i]=reference_normal(macro_normals[i],macro.vertices[i]);
 GlobalResult result;auto& mesh=result.mesh;auto& report=result.report;report.macro_quads=macro.faces.size();report.macro_rotations=macro_rotations;
 report.guide_axis=coarse.guide_axis;report.source_span_mm=span;report.effective_fit_tolerance_mm=fit_tolerance;
 mesh.vertices=macro.vertices;std::vector<Vec3> reference=macro_normals;
 std::map<std::tuple<std::size_t,std::size_t,unsigned>,std::size_t> shared_edges;
 auto edge_vertex=[&](std::size_t a,std::size_t b,unsigned k){if(a>b){std::swap(a,b);k=n-k;}auto id=std::make_tuple(a,b,k);auto found=shared_edges.find(id);if(found!=shared_edges.end())return found->second;
  double t=static_cast<double>(k)/n;auto v=mesh.vertices.size();mesh.vertices.push_back(macro.vertices[a]*(1-t)+macro.vertices[b]*t);reference.push_back(reference_normal(macro_normals[a]*(1-t)+macro_normals[b]*t,mesh.vertices.back()));shared_edges[id]=v;return v;};
 for(auto f:macro.faces){std::vector<std::size_t> grid((n+1)*(n+1));auto at=[&](unsigned i,unsigned j)->std::size_t&{return grid[j*(n+1)+i];};
  at(0,0)=f[0];at(n,0)=f[1];at(n,n)=f[2];at(0,n)=f[3];
  for(unsigned k=1;k<n;++k){at(k,0)=edge_vertex(f[0],f[1],k);at(n,k)=edge_vertex(f[1],f[2],k);at(k,n)=edge_vertex(f[3],f[2],k);at(0,k)=edge_vertex(f[0],f[3],k);}
  for(unsigned j=1;j<n;++j)for(unsigned i=1;i<n;++i){double u=static_cast<double>(i)/n,v=static_cast<double>(j)/n;double weights[]={(1-u)*(1-v),u*(1-v),u*v,(1-u)*v};Vec3 p{},normal{};for(int k=0;k<4;++k){p=p+macro.vertices[f[k]]*weights[k];normal=normal+macro_normals[f[k]]*weights[k];}at(i,j)=mesh.vertices.size();mesh.vertices.push_back(p);reference.push_back(reference_normal(normal,p));}
  for(unsigned j=0;j<n;++j)for(unsigned i=0;i<n;++i)mesh.faces.push_back({at(i,j),at(i+1,j),at(i+1,j+1),at(i,j+1)});
 }
 validate(mesh);
 std::vector<std::vector<std::size_t>> incident(mesh.vertices.size());std::vector<std::set<std::size_t>> neighbors(mesh.vertices.size());
 std::vector<Vec3> face_reference;
 for(std::size_t fi=0;fi<mesh.faces.size();++fi){auto f=mesh.faces[fi];Vec3 nr{};for(auto v:f){incident[v].push_back(fi);nr=nr+reference[v];}const auto center=(mesh.vertices[f[0]]+mesh.vertices[f[1]]+mesh.vertices[f[2]]+mesh.vertices[f[3]])/4;
  face_reference.push_back(reference_normal(nr,center));for(int j=0;j<4;++j){neighbors[f[j]].insert(f[(j+1)%4]);neighbors[f[j]].insert(f[(j+3)%4]);}}
 // A normalized signed Jacobian at each corner detects folds missed by
 // checking only the two triangles on the chosen diagonal.
 auto corner_quality=[&](const Quad& face, const auto& position) {
  std::array<Vec3,4> p;
  for(std::size_t j=0;j<4;++j)p[j]=position(face[j]);
  const auto normal=cross(p[1]-p[0],p[2]-p[0])+cross(p[2]-p[0],p[3]-p[0]);
  const double magnitude=length(normal);
  std::array<double,4> jacobian{};
  for(std::size_t j=0;j<4;++j){
   const auto outgoing=p[(j+1)%4]-p[j],incoming=p[(j+3)%4]-p[j];
   const double scale=length(outgoing)*length(incoming)*magnitude;
   jacobian[j]=scale>1e-24?dot(cross(outgoing,incoming),normal)/scale:-1.;
  }
  return jacobian;
 };
 auto valid_at=[&](std::size_t vertex,Vec3 point,bool repairing=false){for(auto fi:incident[vertex]){auto f=mesh.faces[fi];auto pos=[&](std::size_t v){return v==vertex?point:mesh.vertices[v];};
   const auto before=corner_quality(f,[&](std::size_t v){return mesh.vertices[v];});
   const auto after=corner_quality(f,pos);
   for(std::size_t j=0;j<4;++j)
    if(after[j]<(repairing?(before[j]>=0?0.:-1.):std::min(before[j],.02))-1e-10)return false;
   for(auto t:{Triangle{f[0],f[1],f[2]},Triangle{f[0],f[2],f[3]}}){
    const auto nr=cross(pos(t[1])-pos(t[0]),pos(t[2])-pos(t[0]));
    const double area=length(nr);
    if(area<1e-12)return false;
    double minimum_alignment=.03;
    if(o.local_projection){
     const auto a=mesh.vertices[t[0]],b=mesh.vertices[t[1]],c=mesh.vertices[t[2]];
     const auto previous=cross(b-a,c-a);
     const double previous_area=length(previous);
     if(previous_area>1e-12)
      {
       const double alignment=dot(previous,face_reference[fi])/previous_area;
       minimum_alignment=repairing?(alignment>0?1e-8:-1.):std::min(minimum_alignment,alignment);
      }
    }
    if(o.local_projection){
     if(dot(nr,face_reference[fi])/area<minimum_alignment-1e-10)return false;
    }else if(dot(nr,face_reference[fi])<.03*area)return false;
   }
  }
  return true;};
 std::unique_ptr<MeshMoveGuard> move_guard;
 if(o.local_projection)move_guard=std::make_unique<MeshMoveGuard>(mesh);
 auto commit_move=[&](std::size_t vertex,Vec3 target){
  if(!move_guard){
   mesh.vertices[vertex]=target;
   return true;
  }
  if(move_guard->try_move(vertex,target))return true;
  ++report.collision_rejected_moves;
  return false;
 };
 // Project from the coarse embedding with local orientation safeguards.
 std::vector<Vec3> targets(mesh.vertices.size());
 std::vector<SurfaceHit> anchors(mesh.vertices.size());
 for(std::size_t i=0;i<mesh.vertices.size();++i){
  anchors[i]=surface.nearest(mesh.vertices[i],reference[i],.15);
  targets[i]=anchors[i].point;
 }
 for(unsigned pass=0;pass<16;++pass){std::size_t limited=0;for(std::size_t i=0;i<mesh.vertices.size();++i){auto old=mesh.vertices[i],delta=targets[i]-old;
   if(length(delta)<1e-9)continue;bool accepted=false;for(double t=1;t>=1./1024;t*=.5){auto p=old+delta*t;if(valid_at(i,p)&&commit_move(i,p)){accepted=true;if(t<1)++limited;break;}}if(!accepted)++limited;}
  if(limited==0)break;
 }
 for(std::size_t i=0;i<mesh.vertices.size();++i)if(length(mesh.vertices[i]-targets[i])>1e-6)++report.projection_limited_vertices;
 // Preserve genuine sharp source edges, while permitting atlas poles to redistribute.
 std::map<Edge,std::vector<std::size_t>> source_edges;
 std::vector<Vec3> source_normals;
 for(std::size_t fi=0;fi<source.faces.size();++fi){auto f=source.faces[fi];source_normals.push_back(unit(cross(source.vertices[f[1]]-source.vertices[f[0]],source.vertices[f[2]]-source.vertices[f[0]])));for(int j=0;j<3;++j)source_edges[std::minmax(f[j],f[(j+1)%3])].push_back(fi);}
 std::set<Edge> sharp_edges;for(const auto&[e,faces]:source_edges)if(faces.size()==2&&dot(source_normals[faces[0]],source_normals[faces[1]])<.7071067811865476)sharp_edges.insert(e);
 std::vector<Edge> sharp_list(sharp_edges.begin(),sharp_edges.end());std::map<Edge,std::size_t> sharp_index;std::vector<std::vector<std::size_t>> crease_incident(source.vertices.size());std::vector<std::size_t> parent(sharp_list.size());
 for(std::size_t k=0;k<sharp_list.size();++k){parent[k]=k;sharp_index[sharp_list[k]]=k;crease_incident[sharp_list[k].first].push_back(k);crease_incident[sharp_list[k].second].push_back(k);}
 auto root=[&](std::size_t i){while(parent[i]!=i){parent[i]=parent[parent[i]];i=parent[i];}return i;};
 for(const auto& edges:crease_incident)if(edges.size()==2){auto a=root(edges[0]),b=root(edges[1]);parent[a]=b;}
 std::map<std::size_t,std::vector<Edge>> crease_groups;for(std::size_t k=0;k<sharp_list.size();++k)crease_groups[root(k)].push_back(sharp_list[k]);
 std::vector<bool> pinned(mesh.vertices.size());std::vector<long long> crease_group(mesh.vertices.size(),-1);
 for(std::size_t i=0;i<mesh.vertices.size();++i){auto hit=surface.nearest(mesh.vertices[i]);auto f=source.faces[hit.triangle];for(auto v:f)if(!crease_incident[v].empty()&&crease_incident[v].size()!=2&&length(mesh.vertices[i]-source.vertices[v])<1e-7)pinned[i]=true;
  for(int j=0;j<3;++j){auto edge=std::minmax(f[j],f[(j+1)%3]);if(!sharp_edges.count(edge))continue;auto a=source.vertices[edge.first],b=source.vertices[edge.second],d=b-a;double t=std::clamp(dot(hit.point-a,d)/dot(d,d),0.,1.);if(length(mesh.vertices[i]-(a+d*t))<1e-7)crease_group[i]=static_cast<long long>(root(sharp_index.at(edge)));}}
 auto crease_point=[&](std::size_t i,Vec3 p){Vec3 best{};double distance=1e100;for(auto e:crease_groups.at(static_cast<std::size_t>(crease_group[i]))){auto a=source.vertices[e.first],d=source.vertices[e.second]-a;double t=std::clamp(dot(p-a,d)/dot(d,d),0.,1.);auto q=a+d*t;double dis=dot(q-p,q-p);if(dis<distance){distance=dis;best=q;}}return best;};
 auto crease_tangent=[&](std::size_t i,Vec3 p){Vec3 direction{};double distance=1e100;for(auto e:crease_groups.at(static_cast<std::size_t>(crease_group[i]))){auto a=source.vertices[e.first],d=source.vertices[e.second]-a;double t=std::clamp(dot(p-a,d)/dot(d,d),0.,1.);double dis=dot(a+d*t-p,a+d*t-p);if(dis<distance){distance=dis;direction=unit(d);}}return direction;};
 auto current_hit=[&](std::size_t i,Vec3 p){
  return o.local_projection?anchors[i]:surface.nearest(p,reference[i],.15);
 };
 auto trial_projection=[&](Vec3 p,const SurfaceHit& seed){
  return o.local_projection?surface.nearest_local(p,seed.triangle,seed.normal,.4):
                            surface.nearest(p,seed.normal,.4);
 };
 auto reasonable_step=[&](Vec3 old,Vec3 proposed,Vec3 on_surface,const SurfaceHit& seed){
  return !o.local_projection||length(on_surface-old)<=
         2*length(proposed-old)+length(seed.point-old)+1e-9;
 };
 // Tangential relaxation on the original surface, including unpinned macro poles.
 for(unsigned sweep=0;sweep<o.relax_sweeps;++sweep){
  for(std::size_t i=0;i<mesh.vertices.size();++i){if(pinned[i])continue;auto old=mesh.vertices[i];auto hit=current_hit(i,old);Vec3 avg{};for(auto j:neighbors[i])avg=avg+mesh.vertices[j];avg=avg/static_cast<double>(neighbors[i].size());auto delta=avg-old;if(crease_group[i]>=0){auto tangent=crease_tangent(i,old);delta=tangent*dot(delta,tangent);}else delta=delta-hit.normal*dot(delta,hit.normal);
   for(double t=.35;t>=.35/64;t*=.5){const auto proposed=old+delta*t;
    const bool crease=crease_group[i]>=0;
    const auto target=crease?crease_point(i,proposed):proposed;
    const auto projected=crease&&!o.local_projection?hit:trial_projection(target,hit);
    const auto candidate=crease?target:projected.point;
    if(crease&&o.local_projection&&projected.distance_mm>1e-7)continue;
    if(reasonable_step(old,proposed,candidate,hit)&&valid_at(i,candidate)&&commit_move(i,candidate)){
     anchors[i]=projected;
     break;
    }}
  }
 }
 // Local quality minimization: edge spacing, corner orthogonality and area barrier.
 double source_area=0;for(auto f:source.faces)source_area+=length(cross(source.vertices[f[1]]-source.vertices[f[0]],source.vertices[f[2]]-source.vertices[f[0]]))*.5;
 double global_h=std::sqrt(source_area/mesh.faces.size());std::vector<double> target_h;
 auto source_field=solve_cross_field(source,{coarse.guide_axis,120,guide?.12:.03,coarse.guide_curve});std::vector<FieldSample> axes;
 for(auto f:mesh.faces){auto a=mesh.vertices[f[0]],b=mesh.vertices[f[1]],c=mesh.vertices[f[2]],d=mesh.vertices[f[3]];double area=(length(cross(b-a,c-a))+length(cross(c-a,d-a)))*.5;target_h.push_back(std::clamp(std::sqrt(area),global_h*.5,global_h*2));auto hit=surface.nearest((a+b+c+d)/4);axes.push_back(source_field.samples[hit.triangle]);}
 struct Strip {std::size_t center,left,right;Vec3 normal;};
 std::vector<Strip> strips;
 std::vector<std::vector<std::size_t>> strip_uses(mesh.vertices.size());
 for(std::size_t i=0;i<mesh.vertices.size();++i){
  if(neighbors[i].size()!=4||pinned[i]||crease_group[i]>=0) continue;
  std::set<Edge> adjacent;
  for(auto fi:incident[i]){
   const auto& f=mesh.faces[fi];
   const auto j=std::find(f.begin(),f.end(),i)-f.begin();
   adjacent.insert(std::minmax(f[(j+1)%4],f[(j+3)%4]));
  }
  const auto normal=current_hit(i,mesh.vertices[i]).normal;
  for(auto a:neighbors[i])for(auto b:neighbors[i])if(a<b&&!adjacent.count({a,b})){
   const auto index=strips.size();
   strips.push_back({i,a,b,normal});
   for(auto vertex:{i,a,b}) strip_uses[vertex].push_back(index);
  }
 }
 auto strip_cosine=[](const Strip& strip,const auto& pos){
  auto a=pos(strip.center)-pos(strip.left),b=pos(strip.right)-pos(strip.center);
  a=a-strip.normal*dot(a,strip.normal);
  b=b-strip.normal*dot(b,strip.normal);
  const double denominator=length(a)*length(b);
  return denominator>1e-16?std::clamp(dot(a,b)/denominator,-1.,1.):0.;
 };
 struct FitSample {std::array<double,4> weights;Vec3 target;};std::vector<std::vector<FitSample>> fit_samples(mesh.faces.size());
 auto update_fit=[&](){for(std::size_t fi=0;fi<mesh.faces.size();++fi){auto f=mesh.faces[fi];fit_samples[fi].clear();std::vector<std::array<double,4>> weights{{.5,.5,0,0},{0,.5,.5,0},{0,0,.5,.5},{.5,0,0,.5},{1./3,1./3,1./3,0},{1./3,0,1./3,1./3},{.25,.25,.25,.25}};for(auto w:weights){Vec3 center{};for(int k=0;k<4;++k)center=center+mesh.vertices[f[k]]*w[k];if(o.local_projection){
    const auto strongest=std::max_element(w.begin(),w.end())-w.begin();
    const auto& seed=anchors[f[strongest]];
    fit_samples[fi].push_back({w,surface.nearest_local(center,seed.triangle,seed.normal,.4).point});
   }else fit_samples[fi].push_back({w,surface.nearest(center).point});}}};
 update_fit();
 auto local_energy=[&](std::size_t vertex,Vec3 p){double energy=0;for(auto fi:incident[vertex]){auto f=mesh.faces[fi];auto pos=[&](std::size_t v){return v==vertex?p:mesh.vertices[v];};double h=target_h[fi],area=0,log_mean=0;for(int j=0;j<4;++j){double len=length(pos(f[(j+1)%4])-pos(f[j]));if(len<1e-12)return 1e30;log_mean+=std::log(len)/4;}
   for(auto t:{Triangle{f[0],f[1],f[2]},Triangle{f[0],f[2],f[3]}}){
    const auto n=cross(pos(t[1])-pos(t[0]),pos(t[2])-pos(t[0]));
    const double a=length(n);
    area+=a*.5;
    if(o.local_projection){
     const double deficit=std::max(0.,.03-dot(n,face_reference[fi])/std::max(a,1e-16));
     energy+=o.corner_quality_weight*deficit*deficit;
    }
   }
   energy+=.02*h*h/std::max(area,1e-16);
   for(double j:corner_quality(f,pos)){
    const double deficit=std::max(0.,o.minimum_corner_jacobian-j);
    energy+=o.corner_quality_weight*deficit*deficit;
   }
   for(const auto& fit:fit_samples[fi]){Vec3 center{};for(int k=0;k<4;++k)center=center+pos(f[k])*fit.weights[k];auto d=center-fit.target;energy+=4*dot(d,d)/(fit_tolerance*fit_tolerance);}

   for(int j=0;j<4;++j){auto a=pos(f[j]),e=pos(f[(j+1)%4])-a,prev=pos(f[(j+3)%4])-a;double le=length(e),lp=length(prev);if(le<1e-12||lp<1e-12)return 1e30;double cosine=dot(e,prev)/(le*lp);energy+=std::pow(le/h-1,2)+2*cosine*cosine+.8*std::pow(std::log(le)-log_mean,2);double x=dot(e,axes[fi].u),y=dot(e,axes[fi].v),r=x*x+y*y;if(r>1e-20)energy+=(guide?.35:.08)*(1-(x*x*x*x-6*x*x*y*y+y*y*y*y)/(r*r));}
  }
  if(guide){
   auto pos=[&](std::size_t v){return v==vertex?p:mesh.vertices[v];};
   for(auto index:strip_uses[vertex]) energy+=14*(1-strip_cosine(strips[index],pos));
  }
  return energy;};
 for(unsigned sweep=0;sweep<o.relax_sweeps*3;++sweep){
  if(sweep%5==0)update_fit();
  for(std::size_t i=0;i<mesh.vertices.size();++i){if(pinned[i])continue;auto old=mesh.vertices[i];auto hit=current_hit(i,old);Vec3 seed_axis=std::abs(hit.normal.x)<.8?Vec3{1,0,0}:Vec3{0,1,0};auto t1=crease_group[i]>=0?crease_tangent(i,old):unit(seed_axis-hit.normal*dot(seed_axis,hit.normal)),t2=crease_group[i]>=0?Vec3{}:cross(hit.normal,t1);double eps=global_h*1e-4;double g1=(local_energy(i,old+t1*eps)-local_energy(i,old-t1*eps))/(2*eps),g2=(local_energy(i,old+t2*eps)-local_energy(i,old-t2*eps))/(2*eps);auto gradient=t1*g1+t2*g2;double g=length(gradient);if(g<1e-9||!std::isfinite(g))continue;auto step=gradient*(-std::min(global_h*.2,g*global_h*global_h*.025)/g);double energy=local_energy(i,old);
   for(double scale=1;scale>=1./64;scale*=.5){const auto proposed=old+step*scale;
    const bool crease=crease_group[i]>=0;
    const auto target=crease?crease_point(i,proposed):proposed;
    const auto projected=crease&&!o.local_projection?hit:trial_projection(target,hit);
    const auto candidate=crease?target:projected.point;
    if(crease&&o.local_projection&&projected.distance_mm>1e-7)continue;
    if(reasonable_step(old,proposed,candidate,hit)&&valid_at(i,candidate)&&local_energy(i,candidate)<energy-1e-10&&commit_move(i,candidate)){
     anchors[i]=projected;
     break;
    }}
  }
 }
 if(o.local_projection){
  const auto position=[&](std::size_t v){return mesh.vertices[v];};
  auto face_defect=[&](std::size_t fi,const auto& pos){
   const auto f=mesh.faces[fi];
   double energy=0;
   for(double j:corner_quality(f,pos)){
    const double deficit=std::max(0.,o.minimum_corner_jacobian-j);
    energy+=deficit*deficit;
   }
   for(auto t:{Triangle{f[0],f[1],f[2]},Triangle{f[0],f[2],f[3]}}){
    const auto n=cross(pos(t[1])-pos(t[0]),pos(t[2])-pos(t[0]));
    const double alignment=dot(n,face_reference[fi])/std::max(length(n),1e-16);
    const double deficit=std::max(0.,.18-alignment);
    energy+=4*deficit*deficit;
   }
   return energy;
  };
  // Coordinate search near remaining defects. Existing bad angles may trade
  // quality locally, provided the incident energy falls and no new fold appears.
  for(unsigned pass=0;pass<std::min(40u,o.relax_sweeps);++pass){
   std::set<std::size_t> affected;
   for(std::size_t fi=0;fi<mesh.faces.size();++fi)
    if(face_defect(fi,position)>.025)
     for(auto v:mesh.faces[fi])affected.insert(v);
   std::size_t accepted=0;
   for(auto v:affected){
    if(pinned[v])continue;
    const auto old=mesh.vertices[v];
    const auto seed=anchors[v];
    const bool crease=crease_group[v]>=0;
    const auto axis=std::abs(seed.normal.x)<.8?Vec3{1,0,0}:Vec3{0,1,0};
    const auto u=crease?crease_tangent(v,old):unit(axis-seed.normal*dot(axis,seed.normal));
    const auto w=cross(seed.normal,u);
    const std::array<Vec3,8> directions{u,u*(-1),w,w*(-1),unit(u+w),unit(u-w),unit(w-u),unit((u+w)*(-1))};
    auto energy_at=[&](Vec3 point){
     const auto pos=[&](std::size_t j){return j==v?point:position(j);};
     double value=0;
     for(auto fi:incident[v])value+=face_defect(fi,pos);
     return value+.025*local_energy(v,point);
    };
    double best=energy_at(old);
    SurfaceHit best_hit=seed;
    Vec3 best_point=old;
    for(double scale:{.25,.125,.0625,.03125})for(std::size_t i=0;i<(crease?2u:directions.size());++i){
     const auto proposed=old+directions[i]*(global_h*scale);
     const auto target=crease?crease_point(v,proposed):proposed;
     const auto hit=trial_projection(target,seed);
     const auto candidate=crease?target:hit.point;
     if((crease&&hit.distance_mm>1e-7)||!reasonable_step(old,proposed,candidate,seed)||
        !valid_at(v,candidate,true))continue;
     const double value=energy_at(candidate);
     if(value+1e-8<best){best=value;best_hit=hit;best_point=candidate;}
    }
    if(length(best_point-old)>1e-9&&commit_move(v,best_point)){
     anchors[v]=best_hit;
     ++accepted;
    }
   }
   if(accepted==0)break;
  }
 }
 // Follow the seeded side of the source surface and commit only moves
 // that remove a collision while preserving the incident quads.
 {
  auto collisions=nonadjacent_intersections(triangulated(mesh));
  report.initial_intersections=collisions.intersecting_pairs;
  const auto conflicting_quads=[](const IntersectionReport& intersections){
   std::set<std::size_t> quads;
   for(auto triangle:intersections.intersecting_faces)quads.insert(triangle/2);
   return quads;
  };
  const auto initial_quads=conflicting_quads(collisions);
  report.recovery_quads_initial=initial_quads.size();
  if(collisions.intersecting_pairs&&!move_guard)
   move_guard=std::make_unique<MeshMoveGuard>(mesh);
  auto project_recovery=[&](std::size_t vertex,Vec3 displacement)
      ->std::optional<SurfaceHit>{
   const auto old=mesh.vertices[vertex];
   const auto seed=anchors[vertex];
   const double anchor_distance=length(seed.point-old);
   if(anchor_distance>fit_tolerance)return std::nullopt;
   auto projected=surface.walk_local(seed,displacement);
   if(!projected||length(projected->point-seed.point)<1e-12||
      length(projected->point-old)>2*length(displacement)+anchor_distance+1e-9||
      !valid_at(vertex,projected->point,true))return std::nullopt;
   return projected;
  };
  auto separate_quad=[&](std::size_t face,Vec3 displacement,std::size_t old_count){
   // Test a coordinated move in stages. The original guard and anchors are
   // updated only after the whole move is accepted.
   struct Move {std::size_t vertex;Vec3 old;SurfaceHit hit;};
   std::vector<Move> moves;
   MeshMoveGuard trial(mesh);
   for(auto vertex:mesh.faces[face]){
    if(pinned[vertex]||crease_group[vertex]>=0)continue;
    const auto old=mesh.vertices[vertex];
    auto hit=project_recovery(vertex,displacement);
    if(hit&&trial.try_move(vertex,hit->point))moves.push_back({vertex,old,*hit});
   }
   if(moves.size()>1&&nonadjacent_intersections(triangulated(mesh)).intersecting_pairs<old_count){
    for(const auto& move:moves)anchors[move.vertex]=move.hit;
    report.repair_moves+=moves.size();
    move_guard=std::make_unique<MeshMoveGuard>(mesh);
    return true;
   }
   for(const auto& move:moves)mesh.vertices[move.vertex]=move.old;
   ++report.recovery_trials_rejected;
   return false;
  };
  for(unsigned pass=0;pass<std::min(12u,std::max(1u,o.relax_sweeps)) &&
                       collisions.intersecting_pairs; ++pass){
   bool progress=false;
   for(const auto& pair:collisions.examples){
    const auto first=pair[0]/2, second=pair[1]/2;
    if(first>=mesh.faces.size()||second>=mesh.faces.size()||first==second)continue;
    auto centroid=[&](std::size_t fi){Vec3 p{};for(auto v:mesh.faces[fi])p=p+mesh.vertices[v];return p/4.;};
    auto direction=centroid(first)-centroid(second);
    if(length(direction)<1e-9)continue;
    direction=unit(direction);
    for(const auto& side:std::array<std::pair<std::size_t,double>,2>{
        std::pair<std::size_t,double>{first,1.},std::pair<std::size_t,double>{second,-1.}}){
     for(auto vertex:mesh.faces[side.first]){
      if(pinned[vertex]||crease_group[vertex]>=0)continue;
      for(double scale:{.5,.25,.125,.0625,.03125}){
       const auto displacement=direction*(side.second*std::min(global_h*scale,fit_tolerance));
       const auto projected=project_recovery(vertex,displacement);
       if(!projected||!move_guard->try_move(vertex,projected->point,true)){
        ++report.recovery_trials_rejected;
       }else{
        anchors[vertex]=*projected;
        ++report.repair_moves;
        progress=true;
        break;
       }
      }
      if(progress)break;
     }
     if(progress)break;
    }
    if(progress)break;
   }
   if(!progress){
    std::set<std::size_t> attempted;
    for(const auto& pair:collisions.examples){
     const auto first=pair[0]/2,second=pair[1]/2;
     auto center=[&](std::size_t f){Vec3 sum{};for(auto v:mesh.faces[f])sum=sum+mesh.vertices[v];return sum/4.;};
     const auto delta=center(first)-center(second);
     if(length(delta)<1e-9)continue;
     const auto step=unit(delta)*std::min(.25*global_h,fit_tolerance);
     if(attempted.insert(first).second&&separate_quad(first,step,collisions.intersecting_pairs)){
      progress=true;
      break;
     }
     if(attempted.insert(second).second&&separate_quad(second,step*(-1),collisions.intersecting_pairs)){
      progress=true;
      break;
     }
     if(attempted.size()>=8)break;
    }
   }
   if(!progress)break;
   collisions=nonadjacent_intersections(triangulated(mesh));
  }
  report.remaining_intersections=collisions.intersecting_pairs;
  const auto remaining_quads=conflicting_quads(collisions);
  report.recovery_quads_remaining=remaining_quads.size();
  for(auto quad:initial_quads)if(!remaining_quads.count(quad))++report.recovery_quads_cleared;
 }
 const auto position=[&](std::size_t v){return mesh.vertices[v];};
 std::vector<double> strip_angles,axis_angles;
 const auto measurement_guide=guide?*guide:estimate_longitudinal_guide(source,o.guide_axis);
 for(auto strip:strips){
  const auto center=mesh.vertices[strip.center];
  strip.normal=surface.nearest(center).normal;
  const double angle=std::acos(strip_cosine(strip,position))*180/std::acos(-1.);
  strip_angles.push_back(angle);
  if(angle>15) ++report.flow_kink_samples;
  auto axis=measurement_guide.direction_at(center);
  axis=axis-strip.normal*dot(axis,strip.normal);
  if(length(axis)<.8||measurement_guide.tangents.empty()) continue;
  auto chord=position(strip.right)-position(strip.left);
  chord=chord-strip.normal*dot(chord,strip.normal);
  if(length(chord)<1e-12) continue;
  const double deviation=std::acos(std::clamp(std::abs(dot(unit(axis),unit(chord))),0.,1.))*180/std::acos(-1.);
  if(deviation<=45) axis_angles.push_back(deviation);
 }
 auto p95=[](std::vector<double>& values){
  if(values.empty())return 0.;
  const auto it=values.begin()+static_cast<std::size_t>(.95*(values.size()-1));
  std::nth_element(values.begin(),it,values.end());
  return *it;
 };
 report.flow_samples=strip_angles.size();report.flow_p95_degrees=p95(strip_angles);
 report.axis_samples=axis_angles.size();report.axis_p95_degrees=p95(axis_angles);
 validate(mesh);report.min_angle_degrees=180;report.max_angle_degrees=0;double sum=0;std::size_t samples=0;
 report.projection_limited_vertices=0;
 for(std::size_t i=0;i<mesh.vertices.size();++i){if(neighbors[i].size()==4)++report.regular_vertices;auto d=surface.nearest(mesh.vertices[i]).distance_mm;report.max_vertex_distance_mm=std::max(report.max_vertex_distance_mm,d);if(d>1e-6)++report.projection_limited_vertices;}
 auto sample=[&](Vec3 p){double d=surface.nearest(p).distance_mm;report.sampled_max_distance_mm=std::max(report.sampled_max_distance_mm,d);sum+=d*d;++samples;};
 for(std::size_t fi=0;fi<mesh.faces.size();++fi){auto f=mesh.faces[fi];double shortest=1e100,longest=0;for(int j=0;j<4;++j){auto p=mesh.vertices[f[j]],a=mesh.vertices[f[(j+1)%4]]-p,b=mesh.vertices[f[(j+3)%4]]-p;double la=length(a),lb=length(b);if(la<1e-12||lb<1e-12)throw std::runtime_error("Collapsed global grid edge");double angle=std::acos(std::clamp(dot(a,b)/(la*lb),-1.,1.))*180/std::acos(-1.);report.min_angle_degrees=std::min(report.min_angle_degrees,angle);report.max_angle_degrees=std::max(report.max_angle_degrees,angle);shortest=std::min(shortest,la);longest=std::max(longest,la);sample(p+a*.5);}
  report.max_edge_aspect=std::max(report.max_edge_aspect,longest/shortest);
  for(auto t:{Triangle{f[0],f[1],f[2]},Triangle{f[0],f[2],f[3]}}){auto a=mesh.vertices[t[0]],b=mesh.vertices[t[1]],c=mesh.vertices[t[2]];auto nr=cross(b-a,c-a);double area=length(nr);if(area<1e-12||dot(nr,face_reference[fi])<=0)++report.invalid_triangles;sample((a+b+c)/3);}
 }
 report.sampled_rms_distance_mm=std::sqrt(sum/samples);report.vertices=mesh.vertices.size();report.quads=mesh.faces.size();report.seconds=std::chrono::duration<double>(std::chrono::steady_clock::now()-start).count();return result;
}
}
