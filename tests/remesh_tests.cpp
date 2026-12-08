#include "ou/remesh.hpp"
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <algorithm>
#include <limits>
#include <set>
void require(bool b,const char*s){if(!b)throw std::runtime_error(s);}
int main(int argc,char**argv){try{
 require(argc==2,"fixture path required");auto cube=ou::read_obj(argv[1]);
 ou::TriMesh tri;tri.vertices=cube.vertices;
 for(auto f:cube.faces){tri.faces.push_back({f[0],f[1],f[2]});tri.faces.push_back({f[0],f[2],f[3]});}
 ou::RemeshReport r;auto out=ou::quad_remesh(tri,{24,0.1},r);ou::validate(out);
 require(r.paired_triangles==12&&out.faces.size()==24,"cube should recombine into 6 polygons then 24 conforming quads");
 for(auto p:out.vertices)require(std::abs(std::max({std::abs(p.x),std::abs(p.y),std::abs(p.z)})-10)<1e-10,"cube surface must remain exact");
 auto run_bad=[&](ou::TriMesh bad){bool fail=false;try{ou::RemeshReport rr;(void)ou::quad_remesh(bad,{24,.1},rr);}catch(const std::exception&){fail=true;}require(fail,"bad topology must be rejected");};
 auto open=tri;open.faces.pop_back();run_bad(open);auto flipped=tri;std::swap(flipped.faces[0][0],flipped.faces[0][1]);run_bad(flipped);
 auto duplicate=tri;duplicate.faces.push_back(tri.faces[0]);run_bad(duplicate);
 // Dense, closed genus-one surface forces actual topology-preserving edge collapses.
 ou::TriMesh torus;constexpr int nu=32,nv=16;double pi=std::acos(-1.0);
 for(int i=0;i<nu;++i)for(int j=0;j<nv;++j){double u=2*pi*i/nu,v=2*pi*j/nv;torus.vertices.push_back({(20+5*std::cos(v))*std::cos(u),(20+5*std::cos(v))*std::sin(u),5*std::sin(v)});}
 auto id=[](int i,int j){return static_cast<std::size_t>((i%nu)*nv+j%nv);};
 for(int i=0;i<nu;++i)for(int j=0;j<nv;++j){auto a=id(i,j),b=id(i+1,j),c=id(i+1,j+1),d=id(i,j+1);torus.faces.push_back({a,b,c});torus.faces.push_back({a,c,d});}
 auto ring=ou::quad_remesh(torus,{400,.4},r);ou::validate(ring);require(r.collapses>0,"must simplify dense torus");
 // For closed quad manifolds E=2F; V-F is Euler characteristic.
 require(ring.vertices.size()==ring.faces.size(),"must preserve torus genus (Euler=0)");
 std::vector<std::set<std::size_t>> neighbors(ring.vertices.size());
 for(auto f:ring.faces)for(int j=0;j<4;++j){neighbors[f[j]].insert(f[(j+1)%4]);neighbors[f[j]].insert(f[(j+3)%4]);}
 for(const auto& n:neighbors)require(n.size()>=3,"avoid degree-two quad poles");
 auto tmp=std::filesystem::temp_directory_path()/"ou_quadremesh_fixture.stl";ou::write_tri_stl(cube,tmp);
 auto read=ou::read_binary_stl(tmp);require(read.faces.size()==12&&read.vertices.size()==8,"binary STL reader/writer");std::filesystem::remove(tmp);
 std::cout<<"PASS: pairing, exact cube, invalid STL topology, actual QEM collapse, preserved torus genus, binary STL round trip\n";
}catch(const std::exception&e){std::cerr<<"FAIL: "<<e.what()<<'\n';return 1;}}
