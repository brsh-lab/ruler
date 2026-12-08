#include "ou/nurbs.hpp"
#include "mesh_edges.hpp"
#include <algorithm>
#include <cmath>
#include <map>
#include <fstream>
#include <iomanip>
#include <limits>
#include <stdexcept>
#include <unordered_map>
namespace ou { namespace {
using Edge=std::pair<std::size_t,std::size_t>;
Edge key(std::size_t a,std::size_t b){return std::minmax(a,b);}
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double norm(Vec3 a){return std::sqrt(dot(a,a));}
std::array<double,4> basis(double t){double s=1-t;return {s*s*s,3*s*s*t,3*s*t*t,t*t*t};}
std::array<double,4> derivative(double t){double s=1-t;return {-3*s*s,3*s*s-6*s*t,6*s*t-3*t*t,3*t*t};}
using UV=std::array<int,2>;
struct GridFace {std::size_t root;std::array<UV,4> uv;};
std::array<std::array<double,4>,4> inverse(){
 double a[4][8]{};double knots[4]={0,.25,.75,1};
 for(int i=0;i<4;++i){auto b=basis(knots[i]);for(int j=0;j<4;++j)a[i][j]=b[j];a[i][4+i]=1;}
 for(int i=0;i<4;++i){int p=i;for(int k=i+1;k<4;++k)if(std::abs(a[k][i])>std::abs(a[p][i]))p=k;for(int j=0;j<8;++j)std::swap(a[i][j],a[p][j]);double d=a[i][i];if(std::abs(d)<1e-14)throw std::runtime_error("Singular interpolation basis");for(double&x:a[i])x/=d;for(int k=0;k<4;++k)if(k!=i){double f=a[k][i];for(int j=0;j<8;++j)a[k][j]-=f*a[i][j];}}
 std::array<std::array<double,4>,4> out{};for(int i=0;i<4;++i)for(int j=0;j<4;++j)out[i][j]=a[i][j+4];return out;
}
std::array<BezierPatch,2> split(const BezierPatch&p,bool u){std::array<BezierPatch,2> r;for(int row=0;row<4;++row){Vec3 q[4];auto index=[&](int col){return u?4*row+col:4*col+row;};for(int c=0;c<4;++c)q[c]=p.control[index(c)];Vec3 a=(q[0]+q[1])/2,b=(q[1]+q[2])/2,c=(q[2]+q[3])/2,d=(a+b)/2,e=(b+c)/2,f=(d+e)/2;Vec3 lo[4]={q[0],a,d,f},hi[4]={f,e,c,q[3]};for(int j=0;j<4;++j){r[0].control[index(j)]=lo[j];r[1].control[index(j)]=hi[j];}}return r;}
double chord_bound(const BezierPatch&p){auto a=p.control[0],b=p.control[3],c=p.control[15],d=p.control[12];double dev=0;for(int j=0;j<4;++j)for(int i=0;i<4;++i){double u=i/3.,v=j/3.;Vec3 bil=a*((1-u)*(1-v))+b*(u*(1-v))+c*(u*v)+d*((1-u)*v);dev=std::max(dev,norm(p.control[4*j+i]-bil));}return dev+norm(a-b+c-d)*.25;}
}
PatchJet evaluate(const BezierPatch&p,double u,double v){if(!std::isfinite(u)||!std::isfinite(v)||u<0||u>1||v<0||v>1)throw std::runtime_error("Patch parameters outside [0,1]");auto bu=basis(u),bv=basis(v),du=derivative(u),dv=derivative(v);PatchJet r{};for(int j=0;j<4;++j)for(int i=0;i<4;++i){auto c=p.control[4*j+i];r.point=r.point+c*(bu[i]*bv[j]);r.du=r.du+c*(du[i]*bv[j]);r.dv=r.dv+c*(bu[i]*dv[j]);}return r;}
Mesh interpolating_limit_cage(const Mesh& target,unsigned iterations,bool clamp){
 validate(target);
 if(iterations>100)throw std::runtime_error("Interpolation iteration budget");
 Mesh cage=target;
 std::vector<double> shortest(target.vertices.size(),std::numeric_limits<double>::infinity());
 if(clamp)for(const auto& face:target.faces)for(unsigned i=0;i<4;++i){
  const auto a=face[i],b=face[(i+1)%4];
  const double edge=norm(target.vertices[a]-target.vertices[b]);
  shortest[a]=std::min(shortest[a],edge);
  shortest[b]=std::min(shortest[b],edge);
 }
 for(unsigned k=0;k<iterations;++k){
  const auto points=limit_positions(cage);
  for(std::size_t i=0;i<points.size();++i){
   const auto proposed=cage.vertices[i]+(target.vertices[i]-points[i])*1.1;
   const auto displacement=proposed-target.vertices[i];
   const double distance=norm(displacement),cap=.35*shortest[i];
   cage.vertices[i]=distance>cap?target.vertices[i]+displacement*(cap/distance):proposed;
  }
 }
 return cage;
}
PatchNetwork fit_limit_patches(const Mesh&input){validate(input);if(input.faces.size()>200000)throw std::runtime_error("Patch fitting budget exceeded (200000 faces)");Mesh m=input;std::vector<GridFace> trace;for(std::size_t i=0;i<input.faces.size();++i)trace.push_back({i,{{{0,0},{4,0},{4,4},{0,4}}}});
 for(int level=0;level<2;++level){m=subdivide(m);std::vector<GridFace> next;next.reserve(trace.size()*4);for(auto f:trace){UV center{};for(auto q:f.uv){center[0]+=q[0];center[1]+=q[1];}center[0]/=4;center[1]/=4;for(int j=0;j<4;++j){auto avg=[](UV a,UV b){return UV{(a[0]+b[0])/2,(a[1]+b[1])/2};};next.push_back({f.root,{{f.uv[j],avg(f.uv[j],f.uv[(j+1)%4]),center,avg(f.uv[(j+3)%4],f.uv[j])}}});}}trace=std::move(next);}
 auto limit=limit_positions(m);std::vector<std::array<Vec3,25>> samples(input.faces.size());for(std::size_t i=0;i<m.faces.size();++i)for(int j=0;j<4;++j){auto uv=trace[i].uv[j];samples[trace[i].root][5*uv[1]+uv[0]]=limit[m.faces[i][j]];}
 auto inv=inverse();int k[4]={0,1,3,4};PatchNetwork result;result.cage=input;for(const auto&s:samples){BezierPatch p{};for(int j=0;j<4;++j)for(int i=0;i<4;++i)for(int b=0;b<4;++b)for(int a=0;a<4;++a)p.control[4*j+i]=p.control[4*j+i]+s[5*k[b]+k[a]]*(inv[i][a]*inv[j][b]);result.patches.push_back(p);}return result;
}
namespace {PatchJet edge_jet(const BezierPatch&p,int edge,double t){if(edge==0)return evaluate(p,t,0);if(edge==1)return evaluate(p,1,t);if(edge==2)return evaluate(p,1-t,1);return evaluate(p,0,1-t);}}
namespace {
std::vector<bool> regular_faces(const Mesh& mesh){
 std::vector<unsigned> valence(mesh.vertices.size());
 for(const auto& face:mesh.faces)for(auto vertex:face)++valence[vertex];
 std::vector<bool> regular;
 for(const auto& face:mesh.faces)
  regular.push_back(std::all_of(face.begin(),face.end(),[&](auto v){return valence[v]==4;}));
 return regular;
}
void align_corners(PatchNetwork&n,const std::vector<bool>& fixed){
 validate(n.cage);std::vector<Vec3> normals(n.cage.vertices.size()),fixed_normals(normals.size());int boundary[4][4]={{0,1,2,3},{3,7,11,15},{15,14,13,12},{12,8,4,0}};
 for(std::size_t f=0;f<n.patches.size();++f)for(int j=0;j<4;++j){double u=(j==1||j==2)?1:0,v=j>=2?1:0;auto jet=evaluate(n.patches[f],u,v);auto normal=cross(jet.du,jet.dv);double d=norm(normal);if(d>1e-14){
  auto& target=fixed[f]?fixed_normals[n.cage.faces[f][j]]:normals[n.cage.faces[f][j]];
  target=target+normal/d;
 }}
 for(std::size_t i=0;i<normals.size();++i){
  auto& v=normals[i];
  if(norm(fixed_normals[i])>1e-14)v=fixed_normals[i];
  const double d=norm(v);
  if(d<1e-14)throw std::runtime_error("Undefined corner tangent plane");
  v=v/d;
 }
 std::unordered_map<Edge,std::array<Vec3,4>,detail::EdgeHash> curves;
 curves.reserve(n.patches.size()*2);
 for(bool fixed_pass:{true,false})for(std::size_t f=0;f<n.patches.size();++f)if(fixed[f]==fixed_pass)for(int j=0;j<4;++j){auto a=n.cage.faces[f][j],b=n.cage.faces[f][(j+1)%4];auto k=key(a,b);if(curves.count(k))continue;std::array<Vec3,4> c;for(int i=0;i<4;++i)c[i]=n.patches[f].control[boundary[j][i]];auto da=c[1]-c[0],db=c[2]-c[3];if(!fixed[f]){c[1]=c[0]+da-normals[a]*dot(da,normals[a]);c[2]=c[3]+db-normals[b]*dot(db,normals[b]);}if(a>b)std::reverse(c.begin(),c.end());curves[k]=c;}
 for(std::size_t f=0;f<n.patches.size();++f)if(!fixed[f])for(int j=0;j<4;++j){auto a=n.cage.faces[f][j],b=n.cage.faces[f][(j+1)%4];auto c=curves.at(key(a,b));if(a>b)std::reverse(c.begin(),c.end());for(int i=0;i<4;++i)n.patches[f].control[boundary[j][i]]=c[i];}
}
}
void align_corner_tangent_planes(PatchNetwork&n){
 align_corners(n,std::vector<bool>(n.patches.size()));
}
namespace {
constexpr int interior[4]={5,6,9,10};
using InteriorPoles=std::array<Vec3,4>;
void check_patch_cells(BezierPatch patch,unsigned max_depth,RegularityReport& report);

InteriorPoles interior_poles(const BezierPatch& patch) {
 return {patch.control[5],patch.control[6],patch.control[9],patch.control[10]};
}

bool equal_poles(const InteriorPoles& a,const InteriorPoles& b) {
 return std::equal(a.begin(),a.end(),b.begin(),[](Vec3 x,Vec3 y){
  return x.x==y.x&&x.y==y.y&&x.z==y.z;
 });
}

std::array<Vec3,4> coons_interior_poles(const BezierPatch& patch) {
 const auto& p=patch.control;
 std::array<Vec3,4> result{};
 for(int i=0;i<4;++i){
  const int u=interior[i]%4,v=interior[i]/4;
  const double s=u/3.,t=v/3.;
  const auto across_u=p[4*v]*(1-s)+p[4*v+3]*s;
  const auto across_v=p[u]*(1-t)+p[12+u]*t;
  const auto bilinear=(p[0]*(1-s)+p[3]*s)*(1-t)+(p[12]*(1-s)+p[15]*s)*t;
  result[i]=across_u+across_v-bilinear;
 }
 return result;
}
}
void optimize_seam_planes(PatchNetwork&n,unsigned iterations,bool guarded_coons,bool preserve_regular){
 if(iterations>40)throw std::runtime_error("Seam optimization iteration budget");
 const auto fixed=preserve_regular?regular_faces(n.cage):std::vector<bool>(n.patches.size());
 align_corners(n,fixed);
 const auto count=n.patches.size();
 const auto edges=detail::sorted_edge_uses(n.cage.faces);
 auto unresolved=[](const BezierPatch& patch){
  RegularityReport report;
  check_patch_cells(patch,6,report);
  return report.unresolved_cells;
 };
 struct RegularityCache {
  InteriorPoles last_trial{};
  std::size_t baseline{},accepted{},last_count{};
  bool has_trial=false;
 };
 std::vector<RegularityCache> regularity;
 std::vector<InteriorPoles> targets_coons;
 if(guarded_coons){
  regularity.resize(count);
  targets_coons.resize(count);
  for(std::size_t face=0;face<count;++face)if(!fixed[face]){
   const auto& patch=n.patches[face];
   regularity[face].baseline=regularity[face].accepted=unresolved(patch);
   targets_coons[face]=coons_interior_poles(patch);
  }
 }
 std::vector<std::array<std::array<Vec3,3>,4>> targets(count);
 std::vector<bool> dirty(count,true),changed_targets(count);
 for(unsigned sweep=0;sweep<iterations;++sweep){
 std::fill(changed_targets.begin(),changed_targets.end(),false);
 for(std::size_t i=0;i<edges.size();i+=2){
  const auto& a=edges[i];
  const auto& b=edges[i+1];
  if(fixed[a.face]&&fixed[b.face])continue;
  if(sweep&&(fixed[a.face]||fixed[b.face]||(!dirty[a.face]&&!dirty[b.face])))continue;
  changed_targets[a.face]=changed_targets[b.face]=true;
  auto normal_at=[&](const auto& own,double t){
   const auto jet=edge_jet(n.patches[own.face],own.side,t);
   return cross(jet.du,jet.dv);
  };
  for(int k=0;k<3;++k){
   const double t=(k+1)/4.;
   Vec3 normal;
   if(fixed[a.face])normal=normal_at(a,t);
   else if(fixed[b.face])normal=normal_at(b,1-t);
   else {
    const auto na=normal_at(a,t),nb=normal_at(b,1-t);
    normal=na/std::max(1e-20,norm(na))+nb/std::max(1e-20,norm(nb));
   }
   normal=normal/std::max(1e-20,norm(normal));
   targets[a.face][a.side][k]=normal;
   targets[b.face][b.side][2-k]=normal;
  }
 }
 const double regularizer = guarded_coons ? .02 * std::pow(.85, sweep) : .015;
 for(std::size_t f=0;f<count;++f){
  if(fixed[f])continue;
  // Coons changes the regularizer each sweep, so even unchanged edge
  // targets are insufficient to reuse its least-squares solve.
  if(!guarded_coons&&sweep&&!dirty[f]&&!changed_targets[f])continue;
  const auto old=n.patches[f];
  const auto old_poles=interior_poles(old);
  dirty[f]=false;
  double A[12][13]{};
  for(int i=0;i<12;++i){
   A[i][i]=regularizer;
   const auto c=guarded_coons ? targets_coons[f][i/3] : old.control[interior[i/3]];
   A[i][12]=regularizer*(i%3==0?c.x:i%3==1?c.y:c.z);
  }
 for(int e=0;e<4;++e)for(int k=0;k<3;++k){double t=(k+1)/4.;auto normal=targets[f][e][k];double u=e==0?t:e==1?1:e==2?1-t:0,v=e==0?0:e==1?t:e==2?1:1-t;auto bu=basis(u),bv=basis(v),du=derivative(u),dv=derivative(v);double coefficients[12]{};Vec3 fixed{};for(int j=0;j<4;++j)for(int i=0;i<4;++i){double w=(e%2==0)?bu[i]*dv[j]:du[i]*bv[j];int index=4*j+i;auto it=std::find(interior,interior+4,index);if(it==interior+4)fixed=fixed+old.control[index]*w;else{auto q=(it-interior)*3;coefficients[q]=w*normal.x;coefficients[q+1]=w*normal.y;coefficients[q+2]=w*normal.z;}}
 double rhs=-dot(fixed,normal);for(int i=0;i<12;++i){A[i][12]+=coefficients[i]*rhs;for(int j=0;j<12;++j)A[i][j]+=coefficients[i]*coefficients[j];}}
 for(int i=0;i<12;++i){int pivot=i;for(int k=i+1;k<12;++k)if(std::abs(A[k][i])>std::abs(A[pivot][i]))pivot=k;for(int j=0;j<13;++j)std::swap(A[i][j],A[pivot][j]);double d=A[i][i];if(std::abs(d)<1e-20)throw std::runtime_error("Singular seam solve");for(int j=i;j<13;++j)A[i][j]/=d;for(int k=0;k<12;++k)if(k!=i){double factor=A[k][i];for(int j=i;j<13;++j)A[k][j]-=factor*A[i][j];}}
  for(double alpha:{.7,.35,.175,.0875}){
   auto trial=old;
   for(int i=0;i<4;++i){
    const Vec3 proposed{A[3*i][12],A[3*i+1][12],A[3*i+2][12]};
    const double old_weight=guarded_coons ? 1-alpha : .3;
    trial.control[interior[i]]=old.control[interior[i]]*old_weight+proposed*alpha;
   }
   const auto poles=interior_poles(trial);
   const bool changed=!equal_poles(poles,old_poles);
   if(guarded_coons){
    auto& cache=regularity[f];
    // Boundary poles are fixed after align_corners. A changed interior must
    // be certified even when the movement is below a geometric tolerance.
    auto cells=cache.accepted;
    if(changed){
     if(!cache.has_trial||!equal_poles(cache.last_trial,poles)){
      cache.last_trial=poles;
      cache.last_count=unresolved(trial);
      cache.has_trial=true;
     }
     cells=cache.last_count;
    }
    if(cells>cache.baseline)continue;
    cache.accepted=cells;
   }
   n.patches[f]=trial;
   dirty[f]=changed;
   break;
  }
 }
 }
}
namespace {
Vec3 boundary_control(const BezierPatch& patch, int edge, int along) {
 const std::array<int,4> index{along, 4*along+3, 15-along, 4*(3-along)};
 return patch.control[index[edge]];
}
}

SeamReport check_seams(const PatchNetwork&n){validate(n.cage);if(n.patches.size()!=n.cage.faces.size())throw std::runtime_error("Patch count mismatch");struct Use{std::size_t face;int edge;};std::map<Edge,std::vector<Use>> edges;for(std::size_t f=0;f<n.cage.faces.size();++f)for(int j=0;j<4;++j)edges[key(n.cage.faces[f][j],n.cage.faces[f][(j+1)%4])].push_back({f,j});SeamReport r;const auto regular=regular_faces(n.cage);for(const auto&[e,uses]:edges){(void)e;auto a=uses[0],b=uses[1];const bool regular_pair=regular[a.face]&&regular[b.face];
 if(regular_pair)++r.regular_seams;else ++r.extraordinary_seams;
 // A Bézier curve is a convex combination of its control points.
 // The largest control-point difference therefore bounds the entire seam.
 for(int i=0;i<4;++i){
  const auto delta=boundary_control(n.patches[a.face],a.edge,i)-
                   boundary_control(n.patches[b.face],b.edge,3-i);
  r.max_boundary_gap_bound_mm=std::max(r.max_boundary_gap_bound_mm,norm(delta));
 }
 for(double t:{0.,.1,.25,.5,.75,.9,1.}){auto pa=edge_jet(n.patches[a.face],a.edge,t),pb=edge_jet(n.patches[b.face],b.edge,1-t);r.max_gap_mm=std::max(r.max_gap_mm,norm(pa.point-pb.point));auto na=cross(pa.du,pa.dv),nb=cross(pb.du,pb.dv);double den=norm(na)*norm(nb);if(den<1e-24){++r.degenerate_normal_samples;continue;}const double angle=std::acos(std::clamp(dot(na,nb)/den,-1.,1.))*180/std::acos(-1.);r.max_normal_angle_degrees=std::max(r.max_normal_angle_degrees,angle);auto& maximum=regular_pair?r.regular_max_normal_angle_degrees:r.extraordinary_max_normal_angle_degrees;maximum=std::max(maximum,angle);}}return r;}
Mesh tessellate(const PatchNetwork&n,unsigned steps,bool require_closed){if(steps<1||steps>32||n.patches.size()!=n.cage.faces.size())throw std::runtime_error("Invalid tessellation size/network");if(n.patches.size()*steps*steps>4000000)throw std::runtime_error("Tessellation face budget");Mesh out;out.vertices.resize(n.cage.vertices.size());std::map<std::pair<Edge,unsigned>,std::size_t> edges;
 for(std::size_t f=0;f<n.patches.size();++f){auto face=n.cage.faces[f];std::vector<std::size_t> ids((steps+1)*(steps+1));for(unsigned j=0;j<=steps;++j)for(unsigned i=0;i<=steps;++i){auto point=evaluate(n.patches[f],double(i)/steps,double(j)/steps).point;std::size_t id;int corner=-1;if(i==0&&j==0)corner=0;if(i==steps&&j==0)corner=1;if(i==steps&&j==steps)corner=2;if(i==0&&j==steps)corner=3;if(corner>=0){id=face[corner];out.vertices[id]=point;}else if(i==0||j==0||i==steps||j==steps){int edge;unsigned t;if(j==0){edge=0;t=i;}else if(i==steps){edge=1;t=j;}else if(j==steps){edge=2;t=steps-i;}else{edge=3;t=steps-j;}auto a=face[edge],b=face[(edge+1)%4];if(a>b)t=steps-t;auto k=std::make_pair(key(a,b),t);auto it=edges.find(k);if(it==edges.end()){id=out.vertices.size();edges[k]=id;out.vertices.push_back(point);}else id=it->second;}else{id=out.vertices.size();out.vertices.push_back(point);}ids[j*(steps+1)+i]=id;}
 for(unsigned j=0;j<steps;++j)for(unsigned i=0;i<steps;++i){auto k=j*(steps+1)+i;out.faces.push_back({ids[k],ids[k+1],ids[k+steps+2],ids[k+steps+1]});}}
 if(require_closed)validate(out);return out;
}
namespace {
constexpr auto regularity_weights() {
 const double c2[3]={1,2,1},c3[4]={1,3,3,1},c5[6]={1,5,10,10,5,1};
 std::array<std::array<double,12>,12> weights{};
 for(int j=0;j<4;++j)for(int i=0;i<3;++i)
  for(int b=0;b<3;++b)for(int a=0;a<4;++a)
   weights[3*j+i][4*b+a]=c2[i]*c3[a]/c5[i+a]*c3[j]*c2[b]/c5[j+b];
 return weights;
}

void check_patch_cells(BezierPatch patch,unsigned max_depth,RegularityReport& report) {
 static constexpr auto weights=regularity_weights();
 struct Cell{BezierPatch patch;unsigned depth;};
 std::vector<Cell> pending{{patch,0}};
 while(!pending.empty()){
  const auto cell=pending.back();
  pending.pop_back();
  const auto jet=evaluate(cell.patch,.5,.5);
  auto reference=cross(jet.du,jet.dv);
  const double length=norm(reference);
  bool positive=length>1e-16;
  if(positive){
   reference=reference/length;
   double coefficients[6][6]{};
   Vec3 dv[12];
   const auto& control=cell.patch.control;
   for(int b=0;b<3;++b)for(int a=0;a<4;++a)
    dv[4*b+a]=(control[4*(b+1)+a]-control[4*b+a])*3;
   for(int j=0;j<4;++j)for(int i=0;i<3;++i){
    const auto du=(control[4*j+i+1]-control[4*j+i])*3;
    for(int b=0;b<3;++b)for(int a=0;a<4;++a)
     coefficients[j+b][i+a]+=weights[3*j+i][4*b+a]*dot(cross(du,dv[4*b+a]),reference);
   }
   for(const auto& row:coefficients)for(double value:row)if(value<=1e-15)positive=false;
  }
  if(positive)++report.certified_cells;
  else if(cell.depth>=max_depth)++report.unresolved_cells;
  else for(auto left:split(cell.patch,true))for(auto child:split(left,false))
   pending.push_back({child,cell.depth+1});
 }
}
}

RegularityReport check_patch_regularity(const PatchNetwork& network,unsigned max_depth){
 if(max_depth>8)throw std::runtime_error("Regularity depth budget");
 RegularityReport report;
 for(const auto& patch:network.patches)check_patch_cells(patch,max_depth,report);
 return report;
}
double tessellation_bound(const PatchNetwork&n,unsigned steps){if(!steps||steps>32||(steps&(steps-1)))throw std::runtime_error("Bound requires power of two in [1,32]");double bound=0;for(auto p:n.patches){std::vector<BezierPatch> current{p};for(unsigned s=1;s<steps;s*=2){std::vector<BezierPatch> next;for(auto q:current)for(auto u:split(q,true))for(auto v:split(u,false))next.push_back(v);current=std::move(next);}for(auto q:current)bound=std::max(bound,chord_bound(q));}return bound+1e-10;}
void write_patch_json(const PatchNetwork&n,const std::filesystem::path&path){if(std::filesystem::exists(path))throw std::runtime_error("Patch output exists");std::ofstream o(path);o<<std::setprecision(17)<<"{\"format\":\"OU polynomial bicubic Bezier network v1\",\"degree\":[3,3],\"knots\":[[0,1],[0,1]],\"multiplicities\":[[4,4],[4,4]],\"weights\":1,\"control_order\":\"4*v+u\",\"patches\":[";for(std::size_t i=0;i<n.patches.size();++i){if(i)o<<',';o<<'[';for(int k=0;k<16;++k){if(k)o<<',';auto p=n.patches[i].control[k];o<<'['<<p.x<<','<<p.y<<','<<p.z<<']';}o<<']';}o<<"]}\n";o.flush();if(!o)throw std::runtime_error("Patch write failed");}
}
