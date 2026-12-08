#include "ou/projection.hpp"
#include "mesh_edges.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <numeric>
#include <stdexcept>
namespace ou {
namespace {
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double coord(Vec3 a,int k){return k==0?a.x:k==1?a.y:a.z;}
Vec3 closest(Vec3 p,Vec3 a,Vec3 b,Vec3 c){
 auto ab=b-a,ac=c-a,ap=p-a;double d1=dot(ab,ap),d2=dot(ac,ap);if(d1<=0&&d2<=0)return a;
 auto bp=p-b;double d3=dot(ab,bp),d4=dot(ac,bp);if(d3>=0&&d4<=d3)return b;
 double vc=d1*d4-d3*d2;if(vc<=0&&d1>=0&&d3<=0)return a+ab*(d1/(d1-d3));
 auto cp=p-c;double d5=dot(ab,cp),d6=dot(ac,cp);if(d6>=0&&d5<=d6)return c;
 double vb=d5*d2-d1*d6;if(vb<=0&&d2>=0&&d6<=0)return a+ac*(d2/(d2-d6));
 double va=d3*d6-d5*d4;if(va<=0&&d4-d3>=0&&d5-d6>=0)return b+(c-b)*((d4-d3)/((d4-d3)+(d5-d6)));
 double sum=va+vb+vc;if(std::abs(sum)<1e-30)throw std::runtime_error("Degenerate source triangle in projection");return a+ab*(vb/sum)+ac*(vc/sum);
}
struct Box {Vec3 lo{1e100,1e100,1e100},hi{-1e100,-1e100,-1e100};
 void add(Vec3 p){lo={std::min(lo.x,p.x),std::min(lo.y,p.y),std::min(lo.z,p.z)};hi={std::max(hi.x,p.x),std::max(hi.y,p.y),std::max(hi.z,p.z)};}
 double distance2(Vec3 p)const{double d=0;for(int k=0;k<3;++k){double v=coord(p,k),mn=coord(lo,k),mx=coord(hi,k),s=std::max({mn-v,0.,v-mx});d+=s*s;}return d;}
};
}
struct SourceSurface::Impl {
 TriMesh mesh;std::vector<Vec3> normals,centers;std::vector<std::size_t> indices;
 std::vector<std::array<std::size_t,3>> adjacent;
 struct Node {Box box;int left=-1,right=-1;std::size_t begin{},end{};};std::vector<Node> nodes;
 explicit Impl(const TriMesh&m,bool local):mesh(m){
  if(m.faces.empty())throw std::runtime_error("Empty projection surface");
  for(auto f:m.faces){for(auto i:f)if(i>=m.vertices.size())throw std::runtime_error("Projection triangle index out of range");auto a=m.vertices[f[0]],b=m.vertices[f[1]],c=m.vertices[f[2]];auto n=cross(b-a,c-a);double len=std::sqrt(dot(n,n));if(!std::isfinite(len)||len<1e-14)throw std::runtime_error("Invalid projection triangle");normals.push_back(n/len);centers.push_back((a+b+c)/3);}
  indices.resize(m.faces.size());std::iota(indices.begin(),indices.end(),0);nodes.reserve(m.faces.size()*2);build(0,indices.size());
  if(local)build_adjacency();
 }
 void build_adjacency() {
  const auto no_face=mesh.faces.size();
  adjacent.assign(no_face,{no_face,no_face,no_face});
  const auto uses=detail::sorted_edge_uses(mesh.faces);
  for(std::size_t begin=0;begin<uses.size();){
   auto end=begin+1;
   while(end<uses.size()&&uses[end].edge==uses[begin].edge)++end;
   if(end-begin==2){
    const auto& a=uses[begin];
    const auto& b=uses[begin+1];
    adjacent[a.face][a.side]=b.face;
    adjacent[b.face][b.side]=a.face;
   }
   begin=end;
  }
 }
 int build(std::size_t begin,std::size_t end){int id=static_cast<int>(nodes.size());nodes.push_back({});nodes[id].begin=begin;nodes[id].end=end;
  for(auto i=begin;i<end;++i)for(auto v:mesh.faces[indices[i]])nodes[id].box.add(mesh.vertices[v]);
  if(end-begin>8){auto b=nodes[id].box;int k=0;for(int j=1;j<3;++j)if(coord(b.hi,j)-coord(b.lo,j)>coord(b.hi,k)-coord(b.lo,k))k=j;auto mid=begin+(end-begin)/2;
   std::nth_element(indices.begin()+static_cast<std::ptrdiff_t>(begin),indices.begin()+static_cast<std::ptrdiff_t>(mid),indices.begin()+static_cast<std::ptrdiff_t>(end),[&](auto a,auto c){auto x=coord(centers[a],k),y=coord(centers[c],k);return x!=y?x<y:a<c;});
   int left=build(begin,mid),right=build(mid,end);nodes[id].left=left;nodes[id].right=right;}
  return id;
 }
 void search(int id,Vec3 p,Vec3 reference,double normal_dot,double&best,SurfaceHit&hit)const{
  const auto& n=nodes[id];if(n.box.distance2(p)>best)return;
  if(n.left<0){for(auto i=n.begin;i<n.end;++i){auto f=indices[i];if(normal_dot>-1&&dot(normals[f],reference)<normal_dot)continue;auto t=mesh.faces[f];auto q=closest(p,mesh.vertices[t[0]],mesh.vertices[t[1]],mesh.vertices[t[2]]);double d=dot(q-p,q-p);if(d<best){best=d;hit={q,normals[f],f,std::sqrt(d)};}}}
  else{int a=n.left,b=n.right;if(nodes[a].box.distance2(p)>nodes[b].box.distance2(p))std::swap(a,b);search(a,p,reference,normal_dot,best,hit);search(b,p,reference,normal_dot,best,hit);}
 }
};
SourceSurface::SourceSurface(const TriMesh&m,bool local):impl(std::make_unique<Impl>(m,local)){}
SourceSurface::~SourceSurface()=default;SourceSurface::SourceSurface(SourceSurface&&)noexcept=default;SourceSurface& SourceSurface::operator=(SourceSurface&&)noexcept=default;
Vec3 SourceSurface::project_to_triangle(Vec3 p,std::size_t triangle) const {
 const auto f=impl->mesh.faces.at(triangle);
 const auto& v=impl->mesh.vertices;
 return closest(p,v[f[0]],v[f[1]],v[f[2]]);
}
SurfaceHit SourceSurface::nearest(Vec3 p,Vec3 reference,double normal_dot)const{
 if(!std::isfinite(p.x)||!std::isfinite(p.y)||!std::isfinite(p.z)||!std::isfinite(normal_dot)||normal_dot< -1||normal_dot>1)throw std::runtime_error("Invalid projection query");
 if(normal_dot>-1){double n=std::sqrt(dot(reference,reference));if(n<1e-12||!std::isfinite(n))throw std::runtime_error("Projection normal constraint needs a valid normal");reference=reference/n;}
 double best=std::numeric_limits<double>::infinity();SurfaceHit hit;impl->search(0,p,reference,normal_dot,best,hit);if(!std::isfinite(best))throw std::runtime_error("No source triangle satisfies the projection normal constraint");return hit;
}
SurfaceHit SourceSurface::nearest_local(Vec3 p,std::size_t seed,Vec3 reference,
                                       double normal_dot,unsigned rings)const {
 if(seed>=impl->adjacent.size()||rings>5)throw std::runtime_error("Invalid local projection neighborhood");
 // Degree is at most three; a five-ring walk visits at most 94 faces.
 std::array<std::size_t,94> visited;
 visited[0]=seed;
 std::size_t count=1;
 double best=std::numeric_limits<double>::infinity();
 SurfaceHit hit;
 for(std::size_t begin=0, depth=0; depth<=rings; ++depth){
  const auto end=count;
  for(std::size_t i=begin;i<end;++i){
   const auto face=visited[i];
   const auto normal=impl->normals[face];
   // Do not traverse faces beyond a sharp turn relative to the seed normal.
   if(dot(normal,reference)<normal_dot)continue;
   const auto& v=impl->mesh.faces[face];
   const auto& points=impl->mesh.vertices;
   const auto q=closest(p,points[v[0]],points[v[1]],points[v[2]]);
   const auto d=dot(q-p,q-p);
   if(d<best){best=d;hit={q,normal,face,std::sqrt(d)};}
   if(depth==rings)continue;
   for(auto other:impl->adjacent[face]){
    const auto last=visited.begin()+static_cast<std::ptrdiff_t>(count);
    if(other<impl->mesh.faces.size()&&std::find(visited.begin(),last,other)==last)
     visited[count++]=other;
   }
  }
  begin=end;
 }
 if(!std::isfinite(best))throw std::runtime_error("No eligible local projection triangle");
 return hit;
}

std::optional<SurfaceHit> SourceSurface::walk_local(const SurfaceHit& seed, Vec3 displacement) const {
 constexpr unsigned steps = 3;
 constexpr double minimum_normal_dot = .4;
 auto hit = seed;
 auto direction = displacement / steps;
 for(unsigned step = 0; step < steps; ++step) {
  direction = direction - hit.normal * dot(direction, hit.normal);
  if(dot(direction, direction) < 1e-24) break;
  if(hit.triangle>=impl->adjacent.size() ||
     dot(impl->normals[hit.triangle],hit.normal)<minimum_normal_dot) return std::nullopt;
  hit = nearest_local(hit.point + direction, hit.triangle, hit.normal, minimum_normal_dot, 5);
 }
 return hit;
}

}
