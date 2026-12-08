#include "ou/patch.hpp"
#include <algorithm>
#include <cmath>
#include <limits>
#include <map>
#include <queue>
#include <set>
#include <stdexcept>
#include <tuple>

namespace ou {
namespace {
using Edge=std::pair<std::size_t,std::size_t>;
Edge key(std::size_t a,std::size_t b){return std::minmax(a,b);}
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
double length(Vec3 a){return std::sqrt(dot(a,a));}
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
Vec3 transport(Vec3 v,Vec3 from,Vec3 to){auto k=cross(from,to);double c=dot(from,to);if(c<-.999999)throw std::runtime_error("Patch normal fold");return v+cross(k,v)+cross(k,cross(k,v))/(1+c);}
struct UV {double u{},v{};};
struct Equation {std::size_t a,b;double du,dv;};
std::vector<double> integrate(const std::vector<Equation>& edges,std::size_t n,std::size_t anchor,bool v_axis,unsigned& iterations){
 std::vector<double> rhs(n),diag(n),x(n),r(n),z(n),p(n);
 for(auto e:edges){double d=v_axis?e.dv:e.du;rhs[e.a]-=d;rhs[e.b]+=d;diag[e.a]+=1;diag[e.b]+=1;}
 rhs[anchor]=0;diag[anchor]=1;
 auto apply=[&](const std::vector<double>& input){std::vector<double> out(n);for(auto e:edges){double a=e.a==anchor?0:input[e.a],b=e.b==anchor?0:input[e.b];if(e.a!=anchor)out[e.a]+=a-b;if(e.b!=anchor)out[e.b]+=b-a;}out[anchor]=input[anchor];return out;};
 auto inner=[](const std::vector<double>& a,const std::vector<double>& b){double s=0;for(std::size_t i=0;i<a.size();++i)s+=a[i]*b[i];return s;};
 r=rhs;for(std::size_t i=0;i<n;++i){if(diag[i]==0)throw std::runtime_error("Disconnected patch vertex");z[i]=r[i]/diag[i];}p=z;double rz=inner(r,z),scale=std::max(1.,inner(rhs,rhs));
 iterations=0;
 for(unsigned it=0;it<4000&&inner(r,r)>scale*1e-18;++it){auto ap=apply(p);double denom=inner(p,ap);if(denom<=0||!std::isfinite(denom))throw std::runtime_error("Patch integration lost positive definiteness");double a=rz/denom;for(std::size_t i=0;i<n;++i){x[i]+=a*p[i];r[i]-=a*ap[i];z[i]=r[i]/diag[i];}double next=inner(r,z);double beta=next/rz;for(std::size_t i=0;i<n;++i)p[i]=z[i]+beta*p[i];rz=next;iterations=it+1;}
 if(inner(r,r)>scale*1e-14)throw std::runtime_error("Patch integration did not converge");return x;
}
double orient(UV a,UV b,UV c){return (b.u-a.u)*(c.v-a.v)-(b.v-a.v)*(c.u-a.u);}
bool segment_inside_cell(UV a,UV b,int i,int j){
 // Intersection with the open cell interior, allowing boundaries on grid lines.
 double lo=0,hi=1;double eps=1e-8;
 for(auto t:{std::tuple<double,double,double,double>{a.u,b.u-a.u,i+eps,i+1-eps},{a.v,b.v-a.v,j+eps,j+1-eps}}){auto [p,d,mn,mx]=t;
  if(std::abs(d)<1e-14){if(p<mn||p>mx)return false;}
  else {double u=(mn-p)/d,v=(mx-p)/d;if(u>v)std::swap(u,v);lo=std::max(lo,u);hi=std::min(hi,v);if(lo>hi)return false;}}
 return lo<=hi;
}
}
StructuredPatch structured_patch(const TriMesh& m,const PatchOptions& o){
 if(!std::isfinite(o.radius_mm)||!std::isfinite(o.spacing_mm)||o.radius_mm<=0||o.spacing_mm<=0||o.radius_mm/o.spacing_mm>100)throw std::runtime_error("Invalid patch radius/spacing or excessive grid budget");
 if(!std::isfinite(o.seed.x)||!std::isfinite(o.seed.y)||!std::isfinite(o.seed.z))throw std::runtime_error("Invalid patch seed");
 auto field=solve_cross_field(m,{o.guide_axis,120,.03});
 std::map<Edge,std::vector<std::size_t>> uses;
 for(std::size_t fi=0;fi<m.faces.size();++fi){auto f=m.faces[fi];for(int j=0;j<3;++j)uses[key(f[j],f[(j+1)%3])].push_back(fi);}
 std::vector<std::vector<std::size_t>> adj(m.faces.size());
 for(const auto& entry:uses)if(entry.second.size()==2){auto a=entry.second[0],b=entry.second[1];adj[a].push_back(b);adj[b].push_back(a);}
 std::size_t seed=0;double best=std::numeric_limits<double>::infinity();for(std::size_t i=0;i<field.samples.size();++i){auto d=length(field.samples[i].center-o.seed);if(d<best){best=d;seed=i;}}
 std::vector<double> distance(m.faces.size(),std::numeric_limits<double>::infinity());distance[seed]=0;
 using Item=std::pair<double,std::size_t>;std::priority_queue<Item,std::vector<Item>,std::greater<Item>> queue;queue.push({0,seed});
 while(!queue.empty()){auto [d,f]=queue.top();queue.pop();if(d>distance[f])continue;for(auto g:adj[f]){
  if(dot(field.samples[g].normal,field.samples[seed].normal)<.35)continue;
  double next=d+length(field.samples[f].center-field.samples[g].center);
  if(next<=o.radius_mm&&next<distance[g]){distance[g]=next;queue.push({next,g});}}}
 std::vector<bool> chosen(m.faces.size());std::size_t count=0;for(std::size_t i=0;i<distance.size();++i)if(std::isfinite(distance[i])){chosen[i]=true;++count;}
 if(count<3)throw std::runtime_error("Patch is too small");
 // Reject charts with pinched boundaries or handles rather than force a UV map.
 std::map<Edge,std::vector<std::size_t>> patch_edges;
 std::set<std::size_t> patch_vertices;
 for(std::size_t f=0;f<m.faces.size();++f)if(chosen[f])for(int j=0;j<3;++j){auto t=m.faces[f];patch_vertices.insert(t[j]);patch_edges[key(t[j],t[(j+1)%3])].push_back(f);}
 std::map<std::size_t,std::set<std::size_t>> boundary;
 for(const auto&[e,faces]:patch_edges)if(faces.size()==1){boundary[e.first].insert(e.second);boundary[e.second].insert(e.first);}
 if(static_cast<long long>(patch_vertices.size())-static_cast<long long>(patch_edges.size())+static_cast<long long>(count)!=1)throw std::runtime_error("Selected chart is not a topological disk; reduce radius or move seed");
 for(const auto& entry:boundary)if(entry.second.size()!=2)throw std::runtime_error("Pinched chart boundary; reduce radius or move seed");
 if(boundary.empty())throw std::runtime_error("Chart has no boundary");
 // Lift the fourfold cross to consistently labelled U and V directions on this disk.
 std::vector<Vec3> u(m.faces.size()),v(m.faces.size());std::vector<bool> visited(m.faces.size());
 auto first=field.samples[seed];auto projected=o.guide_axis-first.normal*dot(o.guide_axis,first.normal);auto choose=[&](std::size_t f,Vec3 reference){auto s=field.samples[f];Vec3 bestdir=s.u;double score=-1e30;for(auto x:{s.u,s.v,s.u*-1,s.v*-1}){double d=dot(x,reference);if(d>score){score=d;bestdir=x;}}return bestdir;};
 u[seed]=choose(seed,projected);v[seed]=cross(first.normal,u[seed]);visited[seed]=true;std::queue<std::size_t> bfs;bfs.push(seed);
 while(!bfs.empty()){auto f=bfs.front();bfs.pop();for(auto g:adj[f])if(chosen[g]&&!visited[g]){u[g]=choose(g,transport(u[f],field.samples[f].normal,field.samples[g].normal));v[g]=cross(field.samples[g].normal,u[g]);visited[g]=true;bfs.push(g);}}
 StructuredPatch out;out.report.source_faces=count;
 for(std::size_t f=0;f<m.faces.size();++f)if(chosen[f])for(auto g:adj[f])if(chosen[g]&&f<g&&dot(u[f],transport(u[g],field.samples[g].normal,field.samples[f].normal))<.5)++out.report.lift_conflicts;
 if(out.report.lift_conflicts)throw std::runtime_error("Direction-field singularity/branch conflict inside chart; use smaller chart");
 std::map<std::size_t,std::size_t> local;std::vector<std::size_t> global;
 for(auto i:patch_vertices){local[i]=global.size();global.push_back(i);}
 std::vector<Equation> equations;
 for(const auto&[e,faces]:patch_edges){Vec3 du{},dv{};for(auto f:faces){du=du+u[f];dv=dv+v[f];}du=du/static_cast<double>(faces.size());dv=dv/static_cast<double>(faces.size());auto delta=m.vertices[e.second]-m.vertices[e.first];equations.push_back({local.at(e.first),local.at(e.second),dot(delta,du)/o.spacing_mm,dot(delta,dv)/o.spacing_mm});}
 unsigned iu=0,iv=0;auto uu=integrate(equations,global.size(),local.at(m.faces[seed][0]),false,iu),vv=integrate(equations,global.size(),local.at(m.faces[seed][0]),true,iv);out.report.cg_iterations=std::max(iu,iv);
 std::vector<UV> uv;for(std::size_t i=0;i<global.size();++i)uv.push_back({uu[i],vv[i]});
 double eu=0,ev=0;for(auto e:equations){eu+=std::pow(uu[e.b]-uu[e.a]-e.du,2);ev+=std::pow(vv[e.b]-vv[e.a]-e.dv,2);}out.report.u_gradient_rms=std::sqrt(eu/equations.size());out.report.v_gradient_rms=std::sqrt(ev/equations.size());
 struct ChartTriangle {Triangle f;UV a,b,c;double det;};std::vector<ChartTriangle> chart;
 for(std::size_t f=0;f<m.faces.size();++f)if(chosen[f]){auto t=m.faces[f];auto a=uv[local.at(t[0])],b=uv[local.at(t[1])],c=uv[local.at(t[2])];auto det=orient(a,b,c);if(det<=1e-12)throw std::runtime_error("Folded or degenerate UV triangle; change patch seed/radius");chart.push_back({t,a,b,c,det});}
 std::vector<std::pair<UV,UV>> boundary_uv;std::vector<Edge> boundary_ids;
 for(const auto&[e,faces]:patch_edges)if(faces.size()==1){boundary_uv.push_back({uv[local.at(e.first)],uv[local.at(e.second)]});boundary_ids.push_back(e);}
 for(std::size_t i=0;i<boundary_uv.size();++i)for(std::size_t j=i+1;j<boundary_uv.size();++j){auto ei=boundary_ids[i],ej=boundary_ids[j];if(ei.first==ej.first||ei.first==ej.second||ei.second==ej.first||ei.second==ej.second)continue;
  auto [a,b]=boundary_uv[i];auto [c,d]=boundary_uv[j];
  if(std::max(a.u,b.u)<std::min(c.u,d.u)-1e-10||std::max(c.u,d.u)<std::min(a.u,b.u)-1e-10||std::max(a.v,b.v)<std::min(c.v,d.v)-1e-10||std::max(c.v,d.v)<std::min(a.v,b.v)-1e-10)continue;
  if(orient(a,b,c)*orient(a,b,d)<=1e-16&&orient(c,d,a)*orient(c,d,b)<=1e-16)throw std::runtime_error("UV boundary self-intersection; use a smaller patch");}

 // A sparse UV bin index for piecewise-linear lift to the original triangles.
 std::map<std::pair<int,int>,std::vector<std::size_t>> bins;
 for(std::size_t t=0;t<chart.size();++t){auto c=chart[t];int lo=static_cast<int>(std::floor(std::min({c.a.u,c.b.u,c.c.u}))),hi=static_cast<int>(std::floor(std::max({c.a.u,c.b.u,c.c.u})));int bot=static_cast<int>(std::floor(std::min({c.a.v,c.b.v,c.c.v}))),top=static_cast<int>(std::floor(std::max({c.a.v,c.b.v,c.c.v})));
  for(int i=lo;i<=hi;++i)for(int j=bot;j<=top;++j)bins[{i,j}].push_back(t);}
 auto lift=[&](int i,int j,Vec3& point){UV p{static_cast<double>(i),static_cast<double>(j)};for(auto bi:{std::pair<int,int>{i,j},{i-1,j},{i,j-1},{i-1,j-1}}){auto found=bins.find(bi);if(found==bins.end())continue;for(auto ti:found->second){auto t=chart[ti];double a=orient(t.b,t.c,p)/t.det,b=orient(t.c,t.a,p)/t.det,c=1-a-b;if(std::min({a,b,c})>=-1e-7){point=m.vertices[t.f[0]]*a+m.vertices[t.f[1]]*b+m.vertices[t.f[2]]*c;return true;}}}return false;};
 int umin=static_cast<int>(std::ceil(*std::min_element(uu.begin(),uu.end())-1e-7)),umax=static_cast<int>(std::floor(*std::max_element(uu.begin(),uu.end())+1e-7));int vmin=static_cast<int>(std::ceil(*std::min_element(vv.begin(),vv.end())-1e-7)),vmax=static_cast<int>(std::floor(*std::max_element(vv.begin(),vv.end())+1e-7));
 if(static_cast<long long>(umax-umin+1)*(vmax-vmin+1)>50000)throw std::runtime_error("Patch grid budget exceeded");
 std::map<std::pair<int,int>,Vec3> grid;
 for(int i=umin;i<=umax;++i)for(int j=vmin;j<=vmax;++j){Vec3 p;if(lift(i,j,p))grid[{i,j}]=p;}
 std::map<std::pair<int,int>,std::size_t> vertex_id;
 for(int i=umin;i<umax;++i)for(int j=vmin;j<vmax;++j){std::array<std::pair<int,int>,4> corners{{{i,j},{i+1,j},{i+1,j+1},{i,j+1}}};bool valid=true;for(auto c:corners)if(!grid.count(c))valid=false;if(!valid)continue;
  for(auto e:boundary_uv)if(segment_inside_cell(e.first,e.second,i,j)){valid=false;break;}if(!valid)continue;
  Quad face{};for(int k=0;k<4;++k){auto c=corners[k];if(!vertex_id.count(c)){vertex_id[c]=out.mesh.vertices.size();out.mesh.vertices.push_back(grid.at(c));}face[k]=vertex_id.at(c);}out.mesh.faces.push_back(face);}
 if(out.mesh.faces.empty())throw std::runtime_error("No full interior quad cells; decrease spacing or increase chart radius");
 // Independent output topology check for one open, oriented disk.
 std::map<Edge,std::vector<Edge>> output_edges;std::map<std::size_t,unsigned> boundary_degree;
 std::vector<std::vector<std::size_t>> output_neighbors(out.mesh.vertices.size());
 for(auto f:out.mesh.faces){
  for(auto tri:{Triangle{f[0],f[1],f[2]},Triangle{f[0],f[2],f[3]}}){auto a=out.mesh.vertices[tri[0]],b=out.mesh.vertices[tri[1]],c=out.mesh.vertices[tri[2]];if(dot(cross(b-a,c-a),field.samples[seed].normal)<=1e-14)throw std::runtime_error("Extracted quad triangle is inverted or degenerate");}
  for(int j=0;j<4;++j){output_neighbors[f[j]].push_back(f[(j+1)%4]);output_neighbors[f[(j+1)%4]].push_back(f[j]);}}
 std::set<std::size_t> connected;std::vector<std::size_t> stack{0};while(!stack.empty()){auto i=stack.back();stack.pop_back();if(connected.insert(i).second)for(auto j:output_neighbors[i])if(!connected.count(j))stack.push_back(j);}if(connected.size()!=out.mesh.vertices.size())throw std::runtime_error("Extracted cells are disconnected");
 for(auto f:out.mesh.faces)for(int j=0;j<4;++j)output_edges[key(f[j],f[(j+1)%4])].push_back({f[j],f[(j+1)%4]});
 for(const auto&[e,uses]:output_edges){if(uses.size()==1){++out.report.boundary_edges;++boundary_degree[e.first];++boundary_degree[e.second];}else if(uses.size()!=2||uses[0].first!=uses[1].second||uses[0].second!=uses[1].first)throw std::runtime_error("Extracted grid has a topology error");}
 for(auto entry:boundary_degree)if(entry.second!=2)throw std::runtime_error("Extracted cells touch only at a vertex; choose a different chart");
 if(static_cast<long long>(out.mesh.vertices.size())-static_cast<long long>(output_edges.size())+static_cast<long long>(out.mesh.faces.size())!=1)throw std::runtime_error("Extracted cells are not a single disk");
 out.report.vertices=out.mesh.vertices.size();out.report.quads=out.mesh.faces.size();return out;
}
}
