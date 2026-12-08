#include "ou/nurbs.hpp"
#include "mesh_edges.hpp"
#include <fstream>
#include <iomanip>
#include <sstream>
#include <map>
#include <optional>
#include <set>
#include <stdexcept>
#include <cmath>
#include <algorithm>
#include <numeric>
#include <unordered_map>
namespace ou {namespace {
struct Writer {std::ofstream out;std::size_t next=1;explicit Writer(const std::filesystem::path&p):out(p){out<<std::setprecision(17);}
 std::size_t add(const std::string&s){auto id=next++;out<<'#'<<id<<'='<<s<<";\n";return id;}
 std::size_t point(Vec3 p){std::ostringstream s;s<<std::setprecision(17)<<std::scientific<<std::uppercase<<"CARTESIAN_POINT('',("<<p.x<<','<<p.y<<','<<p.z<<"))";return add(s.str());}
};
std::string ref(std::size_t i){return "#"+std::to_string(i);}
std::string list(const std::vector<std::size_t>&a){std::string s="(";for(std::size_t j=0;j<a.size();++j){if(j)s+=',';s+=ref(a[j]);}return s+")";}
std::pair<std::size_t,std::size_t> write_header(Writer& w){
 w.out<<"ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('OU Surface experimental bicubic BRep'),'2;1');\nFILE_NAME('ou_surface.step','',('BRSH lab'),('BRSH lab'),'OU Surface own STEP writer','OU Surface','');\nFILE_SCHEMA(('AUTOMOTIVE_DESIGN'));\nENDSEC;\nDATA;\n";
 auto app=w.add("APPLICATION_CONTEXT('automotive design')");w.add("APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,"+ref(app)+")");auto prodctx=w.add("PRODUCT_CONTEXT('',"+ref(app)+",'mechanical')");auto product=w.add("PRODUCT('OU Surface','OU Surface','Experimental own NURBS',("+ref(prodctx)+"))");auto formation=w.add("PRODUCT_DEFINITION_FORMATION('','',"+ref(product)+")");auto defctx=w.add("PRODUCT_DEFINITION_CONTEXT('part definition',"+ref(app)+",'design')");auto def=w.add("PRODUCT_DEFINITION('design','',"+ref(formation)+","+ref(defctx)+")");auto shape=w.add("PRODUCT_DEFINITION_SHAPE('','',"+ref(def)+")");
 auto mm=w.add("(LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.))");auto rad=w.add("(NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.))");auto sr=w.add("(NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT())");auto uncertainty=w.add("UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-5),"+ref(mm)+",'distance_accuracy_value','connectivity tolerance, not source fit tolerance')");auto context=w.add("(GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT(("+ref(uncertainty)+")) GLOBAL_UNIT_ASSIGNED_CONTEXT(("+ref(mm)+","+ref(rad)+","+ref(sr)+")) REPRESENTATION_CONTEXT('','3D'))");
 return {shape,context};
}
void write_footer(Writer& w,std::size_t shape,std::size_t context,
                  const std::vector<std::size_t>& faces,bool open){
 std::size_t representation;
 if(open){
  auto shell=w.add("OPEN_SHELL('',"+list(faces)+")");
  auto model=w.add("SHELL_BASED_SURFACE_MODEL('BRSH Ruler profile',("+ref(shell)+"))");
  representation=w.add("MANIFOLD_SURFACE_SHAPE_REPRESENTATION('',("+ref(model)+"),"+ref(context)+")");
 }else{
  auto shell=w.add("CLOSED_SHELL('',"+list(faces)+")");
  auto solid=w.add("MANIFOLD_SOLID_BREP('OU Surface experimental',"+ref(shell)+")");
  representation=w.add("ADVANCED_BREP_SHAPE_REPRESENTATION('',("+ref(solid)+"),"+ref(context)+")");
 }
 w.add("SHAPE_DEFINITION_REPRESENTATION("+ref(shape)+","+ref(representation)+")");w.out<<"ENDSEC;\nEND-ISO-10303-21;\n";w.out.flush();if(!w.out)throw std::runtime_error("STEP write failed");
}

}
static void write_step_network(const PatchNetwork&input,const std::filesystem::path&path,unsigned block_side,bool open){
 if(block_side<1||block_side>4||input.patches.size()%(block_side*block_side))throw std::runtime_error("Invalid STEP block grouping");
 PatchNetwork n;std::vector<std::vector<Vec3>> nets;std::map<std::size_t,std::size_t> ids;unsigned width=3*block_side+1;
 for(std::size_t first=0;first<input.patches.size();first+=block_side*block_side){std::vector<std::size_t>grid((block_side+1)*(block_side+1),static_cast<std::size_t>(-1));std::vector<Vec3>net(width*width);std::vector<bool>set(width*width);for(unsigned y=0;y<block_side;++y)for(unsigned x=0;x<block_side;++x){auto index=first+y*block_side+x;auto f=input.cage.faces[index];unsigned offsets[4]={y*(block_side+1)+x,y*(block_side+1)+x+1,(y+1)*(block_side+1)+x+1,(y+1)*(block_side+1)+x};for(int k=0;k<4;++k){auto&v=grid[offsets[k]];if(v!=static_cast<std::size_t>(-1)&&v!=f[k])throw std::runtime_error("Faces are not an aligned structured STEP block");v=f[k];}for(unsigned j=0;j<4;++j)for(unsigned i=0;i<4;++i){auto target=(3*y+j)*width+3*x+i;auto p=input.patches[index].control[4*j+i];if(set[target]){auto delta=net[target]-p;if(std::sqrt(delta.x*delta.x+delta.y*delta.y+delta.z*delta.z)>1e-8)throw std::runtime_error("STEP block seam control mismatch");}net[target]=p;set[target]=true;}}
 Quad face;std::size_t corners[4]={grid[0],grid[block_side],grid.back(),grid[block_side*(block_side+1)]};unsigned offsets[4]={0,width-1,width*width-1,width*(width-1)};for(int k=0;k<4;++k){auto it=ids.find(corners[k]);if(it==ids.end()){face[k]=n.cage.vertices.size();ids[corners[k]]=face[k];n.cage.vertices.push_back(net[offsets[k]]);}else face[k]=it->second;}n.cage.faces.push_back(face);BezierPatch placeholder{};placeholder.control[0]=net[0];placeholder.control[3]=net[width-1];placeholder.control[15]=net.back();placeholder.control[12]=net[width*(width-1)];n.patches.push_back(placeholder);nets.push_back(std::move(net));}

 if(!check_patch_regularity(input).passed())throw std::runtime_error("STEP continuous patch regularity gate unresolved");
 if(n.patches.empty()||n.patches.size()!=n.cage.faces.size())throw std::runtime_error("STEP patch count mismatch");
 if(std::filesystem::exists(path))throw std::runtime_error("STEP output exists");
 if(open){
  struct Boundary { bool forward; unsigned count; std::array<Vec3,4> points; };
  std::unordered_map<detail::Edge,Boundary,detail::EdgeHash> uses;
  uses.reserve(n.patches.size()*2);
  const int control_indices[4][4]={{0,1,2,3},{3,7,11,15},{15,14,13,12},{12,8,4,0}};
  for(std::size_t f=0;f<input.cage.faces.size();++f){
   const auto& face=input.cage.faces[f];
   for(int e=0;e<4;++e){
    const auto a=face[e],b=face[(e+1)%4];
    if(a==b)throw std::runtime_error("Degenerate open STEP edge");
    const bool forward=a<b;
    std::array<Vec3,4> points;
    for(int i=0;i<4;++i)points[i]=input.patches[f].control[control_indices[e][forward?i:3-i]];
    auto [it,inserted]=uses.emplace(std::minmax(a,b),Boundary{forward,1,points});
    if(inserted)continue;
    auto& use=it->second;
    if(use.count++!=1||use.forward==forward)throw std::runtime_error("Nonmanifold open STEP edge");
    for(int i=0;i<4;++i){
     const auto d=use.points[i]-points[i];
     if(d.x*d.x+d.y*d.y+d.z*d.z>1e-16)throw std::runtime_error("Open STEP seam mismatch");
    }
   }
  }
  if(std::none_of(uses.begin(),uses.end(),[](const auto& use){return use.second.count==1;}))
   throw std::runtime_error("Expected boundary for open STEP shell");
 }else{
  validate(n.cage);
  auto seams=check_seams(input);
  if(seams.max_boundary_gap_bound_mm>1e-8||seams.degenerate_normal_samples)
   throw std::runtime_error("STEP boundary/singularity gate failed");
 }
 // This writer currently supports one connected shell. Reject multiple components.
 std::vector<std::set<std::size_t>> adjacent(n.cage.vertices.size());for(auto f:n.cage.faces)for(int j=0;j<4;++j){adjacent[f[j]].insert(f[(j+1)%4]);adjacent[f[(j+1)%4]].insert(f[j]);}
 std::set<std::size_t>seen;std::vector<std::size_t>stack{0};while(!stack.empty()){auto v=stack.back();stack.pop_back();if(!seen.insert(v).second)continue;for(auto w:adjacent[v])if(!seen.count(w))stack.push_back(w);}if(seen.size()!=adjacent.size())throw std::runtime_error("STEP writer requires one connected shell");
 Writer w(path);
 const auto [shape,context]=write_header(w);
 std::vector<std::size_t>vertices(n.cage.vertices.size());for(std::size_t f=0;f<n.cage.faces.size();++f){int corners[4]={0,3,15,12};for(int j=0;j<4;++j){auto v=n.cage.faces[f][j];if(!vertices[v])vertices[v]=w.add("VERTEX_POINT('',"+ref(w.point(n.patches[f].control[corners[j]]))+")");}}
 std::unordered_map<detail::Edge,std::size_t,detail::EdgeHash> edges;
 edges.reserve(n.cage.faces.size()*2);
 std::vector<std::size_t>faces;std::string multiplicities="(4",knots="(0.";for(unsigned k=1;k<block_side;++k){multiplicities+=",3";std::ostringstream value;value<<std::setprecision(17)<<double(k)/block_side;knots+=","+value.str();}multiplicities+=",4)";knots+=",1.)";
 for(std::size_t f=0;f<n.patches.size();++f){std::vector<std::size_t>cp;for(auto p:nets[f])cp.push_back(w.point(p));std::string grid="(";for(unsigned i=0;i<width;++i){if(i)grid+=',';grid+='(';for(unsigned j=0;j<width;++j){if(j)grid+=',';grid+=ref(cp[width*j+i]);}grid+=')';}grid+=')';auto surface=w.add("B_SPLINE_SURFACE_WITH_KNOTS('',3,3,"+grid+",.UNSPECIFIED.,.F.,.F.,.F.,"+multiplicities+","+multiplicities+","+knots+","+knots+",.UNSPECIFIED.)");std::vector<std::size_t>oriented;
 for(int j=0;j<4;++j){auto a=n.cage.faces[f][j],c=n.cage.faces[f][(j+1)%4];auto k=std::minmax(a,c);auto it=edges.find(k);std::size_t edge;if(it==edges.end()){std::vector<std::size_t>curve;for(unsigned l=0;l<width;++l){auto t=a<c?l:width-1-l;auto index=j==0?t:j==1?width*t+width-1:j==2?width*width-1-t:width*(width-1-t);curve.push_back(cp[index]);}auto geom=w.add("B_SPLINE_CURVE_WITH_KNOTS('',3,"+list(curve)+",.UNSPECIFIED.,.F.,.F.,"+multiplicities+","+knots+",.UNSPECIFIED.)");edge=w.add("EDGE_CURVE('',"+ref(vertices[k.first])+","+ref(vertices[k.second])+","+ref(geom)+",.T.)");edges[k]=edge;}else edge=it->second;oriented.push_back(w.add("ORIENTED_EDGE('',*,*,"+ref(edge)+","+(a<c?".T.":".F.")+")"));}
 auto loop=w.add("EDGE_LOOP('',"+list(oriented)+")");auto bound=w.add("FACE_OUTER_BOUND('',"+ref(loop)+",.T.)");faces.push_back(w.add("ADVANCED_FACE('',("+ref(bound)+"),"+ref(surface)+",.T.)"));}
 write_footer(w,shape,context,faces,open);
}
void write_block_step(const PatchNetwork& n,const std::filesystem::path& p,unsigned side){write_step_network(n,p,side,false);}
void write_open_step(const PatchNetwork& n,const std::filesystem::path& p){write_step_network(n,p,1,true);}
void write_step(const PatchNetwork&n,const std::filesystem::path&p){write_block_step(n,p,1);}namespace {
using ProfileEdge=detail::Edge;
using EdgeUse=std::pair<std::size_t,int>;
using GroupEdges=std::vector<detail::EdgeUse>;
constexpr int edge_controls[4][4]={{0,1,2,3},{3,7,11,15},{15,14,13,12},{12,8,4,0}};
Vec3 step_cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double step_dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
double step_length(Vec3 a){return std::sqrt(step_dot(a,a));}
std::string step_vector(Vec3 p){
 std::ostringstream s;s<<std::scientific<<std::uppercase<<std::setprecision(17);
 s<<'('<<p.x<<','<<p.y<<','<<p.z<<')';
 return s.str();
}

struct SurfaceGroup {
 std::vector<std::size_t> members;
 std::size_t rows{},columns{};
 Vec3 normal{};
 std::vector<int> rotations;
};

std::vector<SurfaceGroup> profile_groups(const PatchNetwork& n,ProfileLayout l,
                                        const GroupEdges& uses){
 std::vector<std::vector<std::size_t>> adjacent(l.first);
 for(std::size_t i=0;i<uses.size();i+=2){
  const auto a=uses[i].face,b=uses[i+1].face;
  if(a<l.first&&b<l.first){adjacent[a].push_back(b);adjacent[b].push_back(a);}
 }
 std::vector<bool> assigned(l.first);
 std::vector<SurfaceGroup> groups;
 for(std::size_t seed=0;seed<l.first;++seed){
  if(assigned[seed])continue;
  const auto& control=n.patches[seed].control;
  const auto x=control[3]-control[0],y=control[12]-control[0];
  auto normal=step_cross(x,y);
  const auto size=step_length(normal);
  if(size<=1e-14){groups.push_back({{seed},1,1,{},{}});assigned[seed]=true;continue;}
  normal=normal/size;
  const auto origin=control[0];
  auto coplanar=[&](std::size_t f){
   const auto& p=n.patches[f].control;
   if(step_dot(step_cross(p[3]-p[0],p[12]-p[0]),normal)<=0)return false;
   return std::all_of(p.begin(),p.end(),[&](auto q){return std::abs(step_dot(q-origin,normal))<=1e-9;});
  };
  if(!coplanar(seed)){groups.push_back({{seed},1,1,{},{}});assigned[seed]=true;continue;}
  SurfaceGroup group{{seed},0,0,normal,{}};
  assigned[seed]=true;
  for(std::size_t i=0;i<group.members.size();++i)
   for(auto neighbor:adjacent[group.members[i]])if(!assigned[neighbor]&&coplanar(neighbor)){
    assigned[neighbor]=true;
    group.members.push_back(neighbor);
   }
  groups.push_back(std::move(group));
 }
 // Keep the geometric knot spans, even though their internal edges are no
 // longer topological boundaries in the exported solid.
 constexpr std::size_t tile=12;
 for(std::size_t y=0;y<l.rows;y+=tile)for(std::size_t x=0;x<l.columns;x+=tile){
  SurfaceGroup group;
  group.rows=std::min(tile,l.rows-y);group.columns=std::min(tile,l.columns-x);
  for(std::size_t j=0;j<group.rows;++j)
   for(std::size_t i=0;i<group.columns;++i)
    group.members.push_back(l.first+(y+j)*l.columns+x+i);
  groups.push_back(std::move(group));
 }
 return groups;
}

// Undo one cubic knot insertion when every control row reproduces the input.
bool remove_grid_knot(std::vector<std::vector<Vec3>>& rows,std::vector<int>& knots,int knot){
 const auto after=std::upper_bound(knots.begin(),knots.end(),knot);
 const auto multiplicity=std::count(knots.begin(),after,knot)-1;
 const auto span=static_cast<std::size_t>(after-knots.begin()-2);
 auto reduced_knots=knots;
 reduced_knots.erase(reduced_knots.begin()+span+1);
 const auto left=span-3;
 const auto right=span-multiplicity;
 auto reduced=rows;
 for(std::size_t row=0;row<rows.size();++row){
  const auto& old=rows[row];
  auto& cps=reduced[row];
  cps.erase(cps.begin()+right);
  for(auto i=left+1;i<=right;++i){
   const double alpha=double(knot-reduced_knots[i])/(reduced_knots[i+3]-reduced_knots[i]);
   if(i<right) cps[i]=(old[i]-cps[i-1]*(1-alpha))/alpha;
   else if(step_length(cps[i-1]*(1-alpha)+cps[i]*alpha-old[i])>1e-10) return false;
  }
 }
 rows=std::move(reduced);
 knots=std::move(reduced_knots);
 return true;
}

std::vector<int> composite_knots(std::size_t spans){
 std::vector<int> knots{0,0,0,0};
 for(std::size_t i=1;i<spans;++i)knots.insert(knots.end(),3,static_cast<int>(i));
 knots.insert(knots.end(),4,static_cast<int>(spans));
 return knots;
}

std::vector<std::vector<Vec3>> transpose_grid(const std::vector<std::vector<Vec3>>& grid){
 std::vector<std::vector<Vec3>> transposed(grid.front().size(),std::vector<Vec3>(grid.size()));
 for(std::size_t row=0;row<grid.size();++row)
  for(std::size_t column=0;column<grid[row].size();++column)
   transposed[column][row]=grid[row][column];
 return transposed;
}

void simplify_grid_knots(std::vector<std::vector<Vec3>>& rows,std::vector<int>& knots,int spans){
 for(int knot=1;knot<spans;++knot)
  if(remove_grid_knot(rows,knots,knot))remove_grid_knot(rows,knots,knot);
}

std::size_t grouped_spline(Writer& w,const PatchNetwork& n,const SurfaceGroup& group){
 const std::size_t width=3*group.columns+1,height=3*group.rows+1;
 std::vector<bool> seen(width*height);
 std::vector<std::vector<Vec3>> control_grid(height,std::vector<Vec3>(width));
 std::vector<std::size_t> grid_vertices((group.rows+1)*(group.columns+1),n.cage.vertices.size());
 for(std::size_t y=0;y<group.rows;++y)for(std::size_t x=0;x<group.columns;++x){
  const auto face=group.members[y*group.columns+x];
  const int rotate=group.rotations.empty()?0:group.rotations[y*group.columns+x];
  const auto stride=group.columns+1;
  const std::size_t corners[]{y*stride+x,y*stride+x+1,(y+1)*stride+x+1,(y+1)*stride+x};
  for(int k=0;k<4;++k){
   auto& vertex=grid_vertices[corners[k]];
   const auto original=n.cage.faces[face][(k+rotate)%4];
   if(vertex!=n.cage.vertices.size()&&vertex!=original)
    throw std::runtime_error("Misaligned grouped STEP grid");
   vertex=original;
  }
  for(std::size_t j=0;j<4;++j)for(std::size_t i=0;i<4;++i){
   const auto index=(3*y+j)*width+3*x+i;
   auto& cp=control_grid[3*y+j][3*x+i];
   const std::size_t control[]={4*j+i,4*i+3-j,4*(3-j)+3-i,4*(3-i)+j};
   const auto point=n.patches[face].control[control[rotate]];
   if(!seen[index]){
    seen[index]=true;
    cp=point;
   }else if(step_length(cp-point)>1e-8){
    throw std::runtime_error("Inconsistent shared control point in packed STEP surface");
   }
  }
 }
 auto u_knots=composite_knots(group.columns);
 auto v_knots=composite_knots(group.rows);
 simplify_grid_knots(control_grid,u_knots,static_cast<int>(group.columns));
 auto columns=transpose_grid(control_grid);
 simplify_grid_knots(columns,v_knots,static_cast<int>(group.rows));
 std::string grid="(";
 for(const auto& column:columns){
  if(grid.size()>1)grid+=',';
  std::vector<std::size_t> refs;
  for(auto point:column)refs.push_back(w.point(point));
  grid+=list(refs);
 }
 grid+=')';
 auto knots=[](const std::vector<int>& full){
  std::string multiplicities="(",values="(";
  for(auto it=full.begin();it!=full.end();){
   const auto next=std::upper_bound(it,full.end(),*it);
   if(it!=full.begin()){multiplicities+=',';values+=',';}
   multiplicities+=std::to_string(next-it);
   values+=std::to_string(*it)+'.';
   it=next;
  }
  return std::make_pair(multiplicities+")",values+")");
 };
 const auto [um,uk]=knots(u_knots);
 const auto [vm,vk]=knots(v_knots);
 return w.add("B_SPLINE_SURFACE_WITH_KNOTS('',3,3,"+grid+",.UNSPECIFIED.,.F.,.F.,.F.,"+
              um+","+vm+","+uk+","+vk+",.UNSPECIFIED.)");
}
}

namespace {
GroupEdges group_edges(const PatchNetwork& n,const std::filesystem::path& path){
 if(std::filesystem::exists(path))throw std::runtime_error("STEP output exists");
 validate(n.cage);
 const auto seams=check_seams(n);
 if(seams.max_boundary_gap_bound_mm>1e-8||seams.degenerate_normal_samples||
    !check_patch_regularity(n).passed())throw std::runtime_error("Grouped STEP patch validation failed");
 return detail::sorted_edge_uses(n.cage.faces);
}

std::array<EdgeUse,2> group_uses(const GroupEdges& uses,ProfileEdge edge){
 const auto it=std::lower_bound(uses.begin(),uses.end(),edge,[](const auto& use,const auto& key){
  return use.edge<key;
 });
 if(it==uses.end()||it+1==uses.end()||it->edge!=edge||(it+1)->edge!=edge)
  throw std::runtime_error("Expected closed grouped edge");
 return {{{it->face,it->side},{(it+1)->face,(it+1)->side}}};
}

std::size_t write_groups(const PatchNetwork& n,const std::filesystem::path& path,
                         const GroupEdges& uses,const std::vector<SurfaceGroup>& groups){
 const auto count=n.cage.faces.size();
 std::vector<std::size_t> membership(count,groups.size());
 for(std::size_t g=0;g<groups.size();++g)for(auto face:groups[g].members){
  if(face>=count||membership[face]!=groups.size())throw std::runtime_error("Overlapping STEP face groups");
  membership[face]=g;
 }
 if(std::find(membership.begin(),membership.end(),groups.size())!=membership.end())
  throw std::runtime_error("STEP face group left an uncovered patch");

 Writer w(path);
 const auto [shape,context]=write_header(w);
 std::unordered_map<ProfileEdge,std::size_t,detail::EdgeHash> edges;
 edges.reserve(uses.size()/2);
 std::vector<std::size_t> vertices(n.cage.vertices.size()),faces;
 const EdgeUse no_edge{count,0};
 std::vector<EdgeUse> outgoing(vertices.size(),no_edge);
 std::vector<std::size_t> boundary_vertices;
 for(std::size_t g=0;g<groups.size();++g){
  const auto& group=groups[g];
  boundary_vertices.clear();
  for(auto face:group.members)for(int e=0;e<4;++e){
   const auto& q=n.cage.faces[face];
   const auto a=q[e],b=q[(e+1)%4];
   const auto pair=group_uses(uses,std::minmax(a,b));
   if(membership[pair[0].first]==membership[pair[1].first])continue;
   if(outgoing[a]!=no_edge)
    throw std::runtime_error("Branch in grouped face boundary");
   outgoing[a]={face,e};
   boundary_vertices.push_back(a);
  }
  struct Loop {std::vector<EdgeUse> segments;double signed_area{};};
  std::vector<Loop> loops;
  std::sort(boundary_vertices.begin(),boundary_vertices.end());
  for(const auto start:boundary_vertices){
   if(outgoing[start]==no_edge)continue;
   Loop loop;
   auto current=start;
   const auto origin=n.cage.vertices[start];
   do{
    if(outgoing[current]==no_edge)throw std::runtime_error("Broken grouped face boundary");
    const auto [f,e]=outgoing[current];
    const auto end=n.cage.faces[f][(e+1)%4];
    loop.segments.emplace_back(f,e);
    loop.signed_area+=step_dot(step_cross(n.cage.vertices[current]-origin,n.cage.vertices[end]-origin),group.normal);
    outgoing[current]=no_edge;
    current=end;
   }while(current!=start);
   loops.push_back(std::move(loop));
  }
  if(loops.empty())throw std::runtime_error("Grouped face has no boundary");
  const auto outer=std::max_element(loops.begin(),loops.end(),[](auto& a,auto& b){return a.signed_area<b.signed_area;});
  if(group.rows&&loops.size()!=1)throw std::runtime_error("Unexpected loop count for spline tile");

  std::size_t surface;
  if(group.rows)surface=grouped_spline(w,n,group);
  else{
   const auto& p=n.patches[group.members.front()].control;
   const auto x=p[3]-p[0];
   const auto normal=w.add("DIRECTION('',"+step_vector(group.normal)+")");
   const auto tangent=w.add("DIRECTION('',"+step_vector(x/step_length(x))+")");
   const auto axes=w.add("AXIS2_PLACEMENT_3D('',"+ref(w.point(p[0]))+","+ref(normal)+","+ref(tangent)+")");
   surface=w.add("PLANE('',"+ref(axes)+")");
  }
  std::vector<std::size_t> bounds;
  for(auto loop=loops.begin();loop!=loops.end();++loop){
   std::vector<std::size_t> oriented;
   for(auto [f,e]:loop->segments){
    const auto a=n.cage.faces[f][e],b=n.cage.faces[f][(e+1)%4];
    const auto edge=std::minmax(a,b);
    if(!edges.count(edge)){
     const auto& cp=n.patches[f].control;
     std::vector<std::size_t> curve;
     for(int i=0;i<4;++i)curve.push_back(w.point(cp[edge_controls[e][a<b?i:3-i]]));
     if(!vertices[edge.first])vertices[edge.first]=w.add("VERTEX_POINT('',"+ref(curve.front())+")");
     if(!vertices[edge.second])vertices[edge.second]=w.add("VERTEX_POINT('',"+ref(curve.back())+")");
     const auto geometry=w.add("B_SPLINE_CURVE_WITH_KNOTS('',3,"+list(curve)+",.UNSPECIFIED.,.F.,.F.,(4,4),(0.,1.),.UNSPECIFIED.)");
     edges[edge]=w.add("EDGE_CURVE('',"+ref(vertices[edge.first])+","+ref(vertices[edge.second])+","+ref(geometry)+",.T.)");
    }
    oriented.push_back(w.add("ORIENTED_EDGE('',*,*,"+ref(edges.at(edge))+","+(a<b?".T.":".F.")+")"));
   }
   const auto loop_id=w.add("EDGE_LOOP('',"+list(oriented)+")");
   bounds.push_back(w.add(std::string(loop==outer?"FACE_OUTER_BOUND":"FACE_BOUND")+"('',"+ref(loop_id)+",.T.)"));
  }
  faces.push_back(w.add("ADVANCED_FACE('',"+list(bounds)+","+ref(surface)+",.T.)"));
 }
 write_footer(w,shape,context,faces,false);
 return faces.size();
}

struct PackedBlock {std::size_t id;int rotation;};

bool smooth_join(const PatchNetwork& n,const GroupEdges& uses,ProfileEdge key){
 const auto faces=group_uses(uses,key);
 auto normal=[&](EdgeUse use,double t){
  const auto [face,edge]=use;
  const double u=edge==0?t:edge==1?1:edge==2?1-t:0;
  const double v=edge==0?0:edge==1?t:edge==2?1:1-t;
  const auto jet=evaluate(n.patches[face],u,v);
  return step_cross(jet.du,jet.dv);
 };
 constexpr double cosine_limit=.999997806755; // 0.12 degrees
 for(double t:{0.,.1,.25,.5,.75,.9,1.}){
  const auto a=normal(faces[0],t),b=normal(faces[1],1-t);
  const double scale=step_length(a)*step_length(b);
  if(!(scale>0&&step_dot(a,b)>=cosine_limit*scale))return false;
 }
 return true;
}

std::vector<SurfaceGroup> pack_blocks(const PatchNetwork& n,const GroupEdges& edges,int cells){
 const int block_faces=cells*cells;
 const std::size_t max_tiles=16/cells;
 const auto count=n.cage.faces.size()/block_faces;
 std::vector<unsigned> valence(n.cage.vertices.size());
 for(const auto& q:n.cage.faces)for(auto vertex:q)++valence[vertex];
 std::vector<Quad> corners;
 corners.reserve(count);
 struct BlockEdge {std::array<std::size_t,2> blocks{};std::size_t count{};bool joinable{};};
 std::unordered_map<ProfileEdge,BlockEdge,detail::EdgeHash> adjacent;
 adjacent.reserve(count*2);
 for(std::size_t id=0;id<count;++id){
  const auto base=id*block_faces;
  const auto& q=n.cage.faces;
  if(cells==1)corners.push_back(q[base]);
  else corners.push_back({q[base][0],q[base+1][1],q[base+3][2],q[base+2][3]});
  const auto& corner=corners.back();
  for(int j=0;j<4;++j){
   const auto a=corner[j],b=corner[(j+1)%4];
   const ProfileEdge key=std::minmax(a,b);
   auto& neighbors=adjacent[key];
   if(!neighbors.count&&valence[a]==4&&valence[b]==4){
    if(cells==1){
     neighbors.joinable=smooth_join(n,edges,key);
    }else{
     const std::array<std::size_t,4> midpoints{q[base][1],q[base+1][2],q[base+3][3],q[base+2][0]};
     const auto m=midpoints[j];
     neighbors.joinable=valence[m]==4&&smooth_join(n,edges,std::minmax(a,m))&&smooth_join(n,edges,std::minmax(m,b));
    }
   }
   if(neighbors.count<neighbors.blocks.size())neighbors.blocks[neighbors.count]=id;
   ++neighbors.count;
  }
 }
 auto corner=[&](PackedBlock block,int i){return corners[block.id][(i+block.rotation)%4];};
 auto next=[&](PackedBlock current,int direction)->std::optional<PackedBlock>{
  const auto a=corner(current,direction),b=corner(current,(direction+1)%4);
  const ProfileEdge key=std::minmax(a,b);
  const auto& uses=adjacent.at(key);
  if(!uses.joinable||uses.count!=2)return std::nullopt;
  const auto id=uses.blocks[0]==current.id?uses.blocks[1]:uses.blocks[0];
  for(int r=0;r<4;++r){
   const PackedBlock candidate{id,r};
   const auto opposite=(direction+2)%4;
   if(corner(candidate,opposite)==b&&corner(candidate,(opposite+1)%4)==a)return candidate;
  }
  return std::nullopt;
 };

 std::vector<SurfaceGroup> groups;
 std::vector<bool> assigned(count);
 for(std::size_t seed=0;seed<count;++seed){
  if(assigned[seed])continue;
  std::vector<std::vector<PackedBlock>> grid{{{seed,0}}};
  std::set<std::size_t> used{seed};
  auto grow=[&](int direction){
   const bool horizontal=direction%2==1;
   const bool forward=direction==1||direction==2;
   if((horizontal?grid.front().size():grid.size())>=max_tiles)return false;
   std::vector<PackedBlock> band;
   std::set<std::size_t> unique;
   const auto length=horizontal?grid.size():grid.front().size();
   for(std::size_t i=0;i<length;++i){
    const auto prior=horizontal?(forward?grid[i].back():grid[i].front()):
                                (forward?grid.back()[i]:grid.front()[i]);
    const auto block=next(prior,direction);
    if(!block||assigned[block->id]||used.count(block->id)||
       !unique.insert(block->id).second)return false;
    if(!band.empty()){
     const auto across=next(band.back(),horizontal?2:1);
     if(!across||across->id!=block->id||across->rotation!=block->rotation)return false;
    }
    band.push_back(*block);
   }
   auto trial=grid;
   if(horizontal){
    for(std::size_t i=0;i<length;++i)
     trial[i].insert(forward?trial[i].end():trial[i].begin(),band[i]);
   }else trial.insert(forward?trial.end():trial.begin(),std::move(band));
   std::map<std::size_t,std::pair<std::size_t,std::size_t>> coordinates;
   for(std::size_t y=0;y<trial.size();++y)for(std::size_t x=0;x<trial[y].size();++x)
    for(int k=0;k<4;++k){
     const auto position=std::make_pair(x+(k==1||k==2),y+(k>=2));
     const auto [it,inserted]=coordinates.emplace(corner(trial[y][x],k),position);
     if(!inserted&&it->second!=position)return false;
    }
   used.insert(unique.begin(),unique.end());
   grid=std::move(trial);
   return true;
  };
  for(;;){
   bool grew=false;
   for(int direction:{1,2,3,0})if(grow(direction))grew=true;
   if(!grew)break;
  }
  SurfaceGroup group;
  group.rows=cells*grid.size();
  group.columns=cells*grid.front().size();
  for(const auto& row:grid)for(int j=0;j<cells;++j)for(const auto block:row)
   for(int i=0;i<cells;++i){
    const int last=cells-1;
    const int face[]={cells*j+i,cells*i+last-j,cells*(last-j)+last-i,cells*(last-i)+j};
    group.members.push_back(block_faces*block.id+face[block.rotation]);
    group.rotations.push_back(block.rotation);
   }
  for(const auto id:used)assigned[id]=true;
  groups.push_back(std::move(group));
 }
 return groups;
}
}

std::size_t write_grouped_profile_step(const PatchNetwork& n,const std::filesystem::path& path,ProfileLayout layout){
 const auto count=n.cage.faces.size();
 if(!layout.rows||!layout.columns||layout.first>count||
    layout.rows>(count-layout.first)/layout.columns||
    layout.rows*layout.columns!=count-layout.first)
  throw std::runtime_error("Invalid grouped profile layout");
 const auto uses=group_edges(n,path);
 return write_groups(n,path,uses,profile_groups(n,layout,uses));
}

std::size_t write_packed_step(const PatchNetwork& n,const std::filesystem::path& path,unsigned cells){
 if((cells!=1&&cells!=2)||n.cage.faces.empty()||n.cage.faces.size()%(cells*cells))
  throw std::runtime_error("Packed STEP requires single quads or aligned 2x2 quad blocks");
 const auto uses=group_edges(n,path);
 return write_groups(n,path,uses,pack_blocks(n,uses,static_cast<int>(cells)));
}

}
