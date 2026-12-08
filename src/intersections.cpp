#include "ou/intersections.hpp"
#include <algorithm>
#include <cmath>
#include <numeric>
#include <stdexcept>
namespace ou {
namespace {
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double length(Vec3 a){return std::sqrt(dot(a,a));}
double coord(Vec3 p,int k){return k==0?p.x:k==1?p.y:p.z;}
struct Box{Vec3 lo{1e100,1e100,1e100},hi{-1e100,-1e100,-1e100};void add(Vec3 p){lo={std::min(lo.x,p.x),std::min(lo.y,p.y),std::min(lo.z,p.z)};hi={std::max(hi.x,p.x),std::max(hi.y,p.y),std::max(hi.z,p.z)};}bool overlaps(const Box&b,double e)const{for(int k=0;k<3;++k)if(coord(hi,k)<coord(b.lo,k)-e||coord(b.hi,k)<coord(lo,k)-e)return false;return true;}};
struct XY{double x,y;};
// Signed distance to the supporting line, in the same units as the
// length tolerance. Raw determinants would compare area to length and give
// false coplanar hits when the projected edges are small.
double orient(XY a,XY b,XY c){
 const auto dx=b.x-a.x,dy=b.y-a.y;
 const auto scale=std::hypot(dx,dy);
 return scale>0?(dx*(c.y-a.y)-dy*(c.x-a.x))/scale:0.;
}
bool on_segment(XY p,XY a,XY b,double e){return std::abs(orient(a,b,p))<=e&&p.x>=std::min(a.x,b.x)-e&&p.x<=std::max(a.x,b.x)+e&&p.y>=std::min(a.y,b.y)-e&&p.y<=std::max(a.y,b.y)+e;}
bool segment2(XY a,XY b,XY c,XY d,double e){double x=orient(a,b,c),y=orient(a,b,d),z=orient(c,d,a),w=orient(c,d,b);if(((x>e&&y< -e)||(x< -e&&y>e))&&((z>e&&w< -e)||(z< -e&&w>e)))return true;return on_segment(a,c,d,e)||on_segment(b,c,d,e)||on_segment(c,a,b,e)||on_segment(d,a,b,e);}
bool inside2(XY p,const std::array<XY,3>&t,double e){double a=orient(t[0],t[1],p),b=orient(t[1],t[2],p),c=orient(t[2],t[0],p);return (a>=-e&&b>=-e&&c>=-e)||(a<=e&&b<=e&&c<=e);}
bool segment_triangle(Vec3 p,Vec3 q,const std::array<Vec3,3>&t,double e){auto a=t[0],v1=t[1]-a,v2=t[2]-a,d=q-p;auto c=cross(d,v2);double det=dot(v1,c);double scale=length(d)*length(v1)*length(v2);if(std::abs(det)<1e-12*std::max(1e-20,scale))return false;double inv=1/det;auto r=p-a;double u=dot(r,c)*inv;if(u< -e||u>1+e)return false;auto s=cross(r,v1);double v=dot(d,s)*inv;if(v< -e||u+v>1+e)return false;double k=dot(v2,s)*inv;return k>=-e&&k<=1+e;}
bool intersect(const std::array<Vec3,3>&a,const std::array<Vec3,3>&b,double e){auto na=cross(a[1]-a[0],a[2]-a[0]),nb=cross(b[1]-b[0],b[2]-b[0]);double la=length(na),lb=length(nb);if(la<1e-14||lb<1e-14)throw std::runtime_error("Degenerate triangle in intersection check");na=na/la;nb=nb/lb;
 double da[3],db[3];for(int i=0;i<3;++i){da[i]=dot(na,b[i]-a[0]);db[i]=dot(nb,a[i]-b[0]);}if((*std::min_element(da,da+3)>e)||(*std::max_element(da,da+3)<-e)||(*std::min_element(db,db+3)>e)||(*std::max_element(db,db+3)<-e))return false;
 if(length(cross(na,nb))<1e-8&&std::max({std::abs(da[0]),std::abs(da[1]),std::abs(da[2])})<=e){int drop=0;for(int k=1;k<3;++k)if(std::abs(coord(na,k))>std::abs(coord(na,drop)))drop=k;auto xy=[&](Vec3 p){return XY{coord(p,(drop+1)%3),coord(p,(drop+2)%3)};};std::array<XY,3> aa,bb;for(int i=0;i<3;++i){aa[i]=xy(a[i]);bb[i]=xy(b[i]);}for(int i=0;i<3;++i)for(int j=0;j<3;++j)if(segment2(aa[i],aa[(i+1)%3],bb[j],bb[(j+1)%3],e))return true;return inside2(aa[0],bb,e)||inside2(bb[0],aa,e);}
 for(int i=0;i<3;++i)if(segment_triangle(a[i],a[(i+1)%3],b,1e-9)||segment_triangle(b[i],b[(i+1)%3],a,1e-9))return true;return false;
}
}
TriMesh triangulated(const Mesh&m){TriMesh out;out.vertices=m.vertices;for(auto f:m.faces){out.faces.push_back({f[0],f[1],f[2]});out.faces.push_back({f[0],f[2],f[3]});}return out;}
IntersectionReport nonadjacent_intersections(const TriMesh&m,double tolerance){
 if(!std::isfinite(tolerance)||tolerance<=0)throw std::runtime_error("Invalid intersection tolerance");if(m.faces.empty())throw std::runtime_error("Empty intersection mesh");
 std::vector<Box> boxes;std::vector<Vec3> centers;for(auto f:m.faces){Box b;Vec3 c{};for(auto i:f){if(i>=m.vertices.size())throw std::runtime_error("Bad intersection vertex index");auto p=m.vertices[i];if(!std::isfinite(p.x)||!std::isfinite(p.y)||!std::isfinite(p.z))throw std::runtime_error("Non-finite intersection geometry");b.add(p);c=c+p;}boxes.push_back(b);centers.push_back(c/3);}
 struct Node{Box box;int left=-1,right=-1;std::size_t begin{},end{};};std::vector<Node> nodes;nodes.reserve(m.faces.size()*2);std::vector<std::size_t> indices(m.faces.size());std::iota(indices.begin(),indices.end(),0);
 auto build=[&](auto&&self,std::size_t begin,std::size_t end)->int{int id=static_cast<int>(nodes.size());nodes.push_back({});nodes[id].begin=begin;nodes[id].end=end;for(auto i=begin;i<end;++i){nodes[id].box.add(boxes[indices[i]].lo);nodes[id].box.add(boxes[indices[i]].hi);}if(end-begin>8){auto b=nodes[id].box;int k=0;for(int j=1;j<3;++j)if(coord(b.hi,j)-coord(b.lo,j)>coord(b.hi,k)-coord(b.lo,k))k=j;auto mid=begin+(end-begin)/2;std::nth_element(indices.begin()+static_cast<std::ptrdiff_t>(begin),indices.begin()+static_cast<std::ptrdiff_t>(mid),indices.begin()+static_cast<std::ptrdiff_t>(end),[&](auto a,auto c){double x=coord(centers[a],k),y=coord(centers[c],k);return x!=y?x<y:a<c;});int l=self(self,begin,mid),r=self(self,mid,end);nodes[id].left=l;nodes[id].right=r;}return id;};build(build,0,indices.size());
 IntersectionReport report;
 std::vector<bool> involved(m.faces.size());
 for(std::size_t i=0;i<m.faces.size();++i){std::vector<int> stack{0};while(!stack.empty()){int id=stack.back();stack.pop_back();const auto&n=nodes[id];if(!boxes[i].overlaps(n.box,tolerance))continue;if(n.left>=0){stack.push_back(n.left);stack.push_back(n.right);continue;}
   for(auto k=n.begin;k<n.end;++k){auto j=indices[k];if(j<=i||!boxes[i].overlaps(boxes[j],tolerance))continue;bool shared=false;for(auto a:m.faces[i])for(auto b:m.faces[j])if(a==b)shared=true;if(shared){++report.skipped_vertex_adjacent_pairs;continue;}++report.candidate_pairs;std::array<Vec3,3>a,b;for(int v=0;v<3;++v){a[v]=m.vertices[m.faces[i][v]];b[v]=m.vertices[m.faces[j][v]];}if(intersect(a,b,tolerance)){++report.intersecting_pairs;involved[i]=involved[j]=true;if(report.examples.size()<32)report.examples.push_back({i,j});}}
  }}
 for(std::size_t i=0;i<involved.size();++i)
  if(involved[i])report.intersecting_faces.push_back(i);
 return report;
}
namespace {
using Points = std::array<Vec3,3>;
bool shares_vertex(const Triangle& a,const Triangle& b){
 for(auto v:a)if(std::find(b.begin(),b.end(),v)!=b.end())return true;
 return false;
}

bool swept_intersects(const Points& old,const Points& next,const Points& obstacle,int moving,double tolerance){
 const std::array<Vec3,4> swept{old[0],old[1],old[2],next[moving]};
 constexpr int sides[4][3]={{1,2,3},{0,3,2},{0,1,3},{0,2,1}};
 bool inside=true;
 for(int opposite=0;opposite<4;++opposite){
  const auto& side=sides[opposite];
  const Points face{swept[side[0]],swept[side[1]],swept[side[2]]};
  const auto normal=cross(face[1]-face[0],face[2]-face[0]);
  const double scale=length(normal);
  if(scale<1e-14){inside=false;continue;}
  if(intersect(face,obstacle,tolerance))return true;
  const double reference=dot(normal,swept[opposite]-face[0])/scale;
  const double position=dot(normal,obstacle[0]-face[0])/scale;
  if(std::abs(reference)<=tolerance||position*(reference>0?1.:-1.)< -tolerance)inside=false;
 }
 // A static triangle contained in a nondegenerate swept tetrahedron also collides.
 return inside;
}
}

struct MeshMoveGuard::Impl {
 struct Node { Box box; std::size_t begin{},end{}; int left=-1,right=-1,parent=-1; };
 Mesh& mesh;
 std::vector<Triangle> faces;
 std::vector<std::vector<std::size_t>> incident;
 std::vector<std::size_t> order;
 std::vector<int> leaves;
 std::vector<Node> nodes;
 static constexpr double tolerance=1e-8;

 explicit Impl(Mesh& m):mesh(m),faces(triangulated(m).faces),incident(m.vertices.size()),
                       order(faces.size()),leaves(faces.size()){
  if(faces.empty())throw std::runtime_error("Empty motion guard mesh");
  std::iota(order.begin(),order.end(),0);
  for(std::size_t i=0;i<faces.size();++i)for(auto v:faces[i])incident.at(v).push_back(i);
  build(0,faces.size(),-1);
 }

 Points points(std::size_t id)const{
  const auto& face=faces[id];
  return {mesh.vertices[face[0]],mesh.vertices[face[1]],mesh.vertices[face[2]]};
 }

 void refit(int index){
  auto& n=nodes[index];
  n.box=Box{};
  if(n.left>=0){
   for(int child:{n.left,n.right}){
    n.box.add(nodes[child].box.lo);
    n.box.add(nodes[child].box.hi);
   }
   return;
  }
  for(auto i=n.begin;i<n.end;++i)for(auto p:points(order[i]))n.box.add(p);
 }

 int build(std::size_t begin,std::size_t end,int parent){
  const int id=static_cast<int>(nodes.size());
  nodes.push_back({});
  nodes[id].begin=begin;nodes[id].end=end;nodes[id].parent=parent;
  refit(id);
  if(end-begin<=8){
   for(auto i=begin;i<end;++i)leaves[order[i]]=id;
   return id;
  }
  const auto span=nodes[id].box.hi-nodes[id].box.lo;
  int axis=0;
  for(int j=1;j<3;++j)if(coord(span,j)>coord(span,axis))axis=j;
  const auto mid=(begin+end)/2;
  std::nth_element(order.begin()+begin,order.begin()+mid,order.begin()+end,[&](auto a,auto b){
   const auto x=points(a),y=points(b);
   const double u=coord(x[0]+x[1]+x[2],axis),v=coord(y[0]+y[1]+y[2],axis);
   return u==v?a<b:u<v;
  });
  const int left=build(begin,mid,id),right=build(mid,end,id);
  nodes[id].left=left;nodes[id].right=right;
  return id;
 }

 bool try_move(std::size_t vertex,Vec3 point,bool require_reduction){
  if(!std::isfinite(point.x)||!std::isfinite(point.y)||!std::isfinite(point.z))return false;
  if(length(point-mesh.vertices.at(vertex))<1e-12)return !require_reduction;
  bool resolved_pair=false;
  for(auto f:incident.at(vertex)){
   const auto old=points(f);
   auto next=old;
   const int moving=static_cast<int>(std::find(faces[f].begin(),faces[f].end(),vertex)-faces[f].begin());
   next[moving]=point;
   Box swept;
   for(auto p:old)swept.add(p);
   swept.add(point);
   std::vector<int> pending{0};
   while(!pending.empty()){
    const auto index=pending.back();
    pending.pop_back();
    const auto& node=nodes[index];
    if(!swept.overlaps(node.box,tolerance))continue;
    if(node.left>=0){pending.push_back(node.left);pending.push_back(node.right);continue;}
    for(auto i=node.begin;i<node.end;++i){
     const auto g=order[i];
     if(shares_vertex(faces[f],faces[g]))continue;
     const auto obstacle=points(g);
     Box box;
     for(auto p:obstacle)box.add(p);
     if(!swept.overlaps(box,tolerance))continue;
     if(require_reduction){
      if(intersect(old,obstacle,tolerance)){
       resolved_pair |= !intersect(next,obstacle,tolerance);
      }else if(intersect(next,obstacle,tolerance)||
               swept_intersects(old,next,obstacle,moving,tolerance))return false;
     }else if((intersect(next,obstacle,tolerance)||swept_intersects(old,next,obstacle,moving,tolerance))&&
              !intersect(old,obstacle,tolerance))return false;
    }
   }
  }
  if(require_reduction&&!resolved_pair)return false;
  mesh.vertices[vertex]=point;
  for(auto f:incident[vertex])
   for(int node=leaves[f];node>=0;node=nodes[node].parent)refit(node);
  return true;
 }
};

MeshMoveGuard::MeshMoveGuard(Mesh& mesh):impl(std::make_unique<Impl>(mesh)){}
MeshMoveGuard::~MeshMoveGuard()=default;
bool MeshMoveGuard::try_move(std::size_t vertex,Vec3 point,bool require_reduction){
 return impl->try_move(vertex,point,require_reduction);
}

}
