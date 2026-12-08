#include "ou/surface.hpp"
#include <algorithm>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <stdexcept>
#include <string>

void require(bool ok,const std::string& msg) { if(!ok) throw std::runtime_error(msg); }
void near(double a,double b,const std::string& msg) { require(std::abs(a-b)<1e-10,msg); }
template<class F> void rejects(F f,const std::string& msg) {
    bool thrown=false; try { f(); } catch(const std::exception&) { thrown=true; }
    require(thrown,msg);
}
int main(int argc,char**argv) {
    try {
        require(argc==2,"Test requires fixture path");
        auto cube=ou::read_obj(argv[1]);
        auto once=ou::subdivide(cube);
        require(once.vertices.size()==26 && once.faces.size()==24,"Euler counts after subdivision");
        ou::validate(once);
        near(once.vertices[0].x,-50.0/9.0,"Known Catmull-Clark cube stencil");
        auto limit=ou::limit_positions(cube);
        near(limit[0].x,-5,"Known extraordinary-valence limit point");
        auto refined_limit=ou::limit_positions(once);
        for(std::size_t i=0;i<cube.vertices.size();++i) {
            near(limit[i].x,refined_limit[i].x,"Limit invariant under subdivision: x");
            near(limit[i].y,refined_limit[i].y,"Limit invariant under subdivision: y");
            near(limit[i].z,refined_limit[i].z,"Limit invariant under subdivision: z");
        }
        // A closed genus-one cage exercises regular valence-four stencils.
        ou::Mesh torus;
        constexpr int nu=12,nv=8;
        const double pi=std::acos(-1.0);
        for(int i=0;i<nu;++i) for(int j=0;j<nv;++j) {
            double u=2*pi*i/nu,v=2*pi*j/nv;
            torus.vertices.push_back({(20+5*std::cos(v))*std::cos(u),
                                      (20+5*std::cos(v))*std::sin(u),5*std::sin(v)});
        }
        auto index=[](int i,int j){return static_cast<std::size_t>((i%nu)*nv+j%nv);};
        for(int i=0;i<nu;++i) for(int j=0;j<nv;++j)
            torus.faces.push_back({index(i,j),index(i+1,j),index(i+1,j+1),index(i,j+1)});
        auto torus_next=ou::subdivide(torus);
        ou::validate(torus_next);
        require(torus_next.vertices.size()==384 && torus_next.faces.size()==384,"Genus-one topology preserved");
        auto tl=ou::limit_positions(torus),tn=ou::limit_positions(torus_next);
        for(std::size_t i=0;i<tl.size();++i) {
            near(tl[i].x,tn[i].x,"Regular limit invariant x");
            near(tl[i].y,tn[i].y,"Regular limit invariant y");
            near(tl[i].z,tn[i].z,"Regular limit invariant z");
        }
        auto twice=ou::refine(cube,2);
        require(twice.vertices.size()==98 && twice.faces.size()==96,"Two levels: V/F counts");
        auto moved=cube;
        for(auto& p:moved.vertices) p=p*2+ou::Vec3{13,-4,7};
        moved=ou::subdivide(moved);
        for(std::size_t i=0;i<once.vertices.size();++i) {
            near(moved.vertices[i].x,once.vertices[i].x*2+13,"Affine invariance x");
            near(moved.vertices[i].y,once.vertices[i].y*2-4,"Affine invariance y");
            near(moved.vertices[i].z,once.vertices[i].z*2+7,"Affine invariance z");
        }
        auto open=cube; open.faces.pop_back();
        rejects([&]{ou::validate(open);},"Reject open mesh");
        auto flipped=cube; std::reverse(flipped.faces[0].begin(),flipped.faces[0].end());
        rejects([&]{ou::validate(flipped);},"Reject inconsistent orientation");
        auto bad=cube; bad.vertices[0].x=std::numeric_limits<double>::infinity();
        rejects([&]{ou::validate(bad);},"Reject non-finite coordinates");
        auto pinched=cube;
        for(std::size_t i=1;i<cube.vertices.size();++i) pinched.vertices.push_back(cube.vertices[i]+ou::Vec3{30,0,0});
        for(auto f:cube.faces) { for(auto& v:f) if(v) v+=7; pinched.faces.push_back(f); }
        rejects([&]{ou::validate(pinched);},"Reject pinched vertex with closed edge fans");
        rejects([&]{ou::refine(cube,4,100);},"Reject resource budget before allocation");
        auto temporary=std::filesystem::temp_directory_path()/"ou_surface_core_roundtrip.obj";
        ou::write_obj(twice,temporary);
        auto readback=ou::read_obj(temporary);
        require(readback.faces==twice.faces,"OBJ round trip preserves topology");
        for(std::size_t i=0;i<twice.vertices.size();++i)
            near(readback.vertices[i].x,twice.vertices[i].x,"OBJ precision");
        std::filesystem::remove(temporary);
        std::cout<<"PASS: known stencils, limit invariance, affine invariance, topology, rejection, OBJ round trip\n";
    } catch(const std::exception&e) { std::cerr<<"FAIL: "<<e.what()<<'\n';return 1; }
}
