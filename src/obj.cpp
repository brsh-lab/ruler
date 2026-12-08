#include "ou/surface.hpp"
#include <cmath>
#include <fstream>
#include <iomanip>
#include <sstream>
#include <stdexcept>
#include <string>

namespace ou {
Mesh read_obj(const std::filesystem::path& path) {
    std::ifstream in(path);
    if(!in) throw std::runtime_error("Cannot open input OBJ: "+path.string());
    Mesh m; std::string line; std::size_t number=0;
    while(std::getline(in,line)) {
        ++number;
        std::istringstream row(line); std::string kind; row>>kind;
        if(kind=="v") {
            Vec3 p;
            if(!(row>>p.x>>p.y>>p.z)) throw std::runtime_error("Invalid vertex on line "+std::to_string(number));
            m.vertices.push_back(p);
        } else if(kind=="f") {
            std::vector<std::size_t> indices; std::string token;
            while(row>>token) {
                if(token.front()=='#') break;
                auto s=token.substr(0,token.find('/')); std::size_t used{};
                auto index=std::stoll(s,&used);
                if(used!=s.size()||index==0) throw std::runtime_error("Invalid OBJ face index");
                auto resolved=index>0?index-1:static_cast<long long>(m.vertices.size())+index;
                if(resolved<0||static_cast<std::size_t>(resolved)>=m.vertices.size())
                    throw std::runtime_error("OBJ face index out of range");
                indices.push_back(static_cast<std::size_t>(resolved));
            }
            if(indices.size()!=4) throw std::runtime_error("Only quad faces supported; line "+std::to_string(number));
            m.faces.push_back({indices[0],indices[1],indices[2],indices[3]});
        }
    }
    validate(m); return m;
}
void write_obj(const Mesh& m,const std::filesystem::path& path) {
    std::ofstream out(path);
    if(!out) throw std::runtime_error("Cannot create OBJ: "+path.string());
    out<<"# OU Surface 0.1 - millimetres; finite tessellation, NOT CAD/NURBS\n"<<std::setprecision(17);
    for(auto p:m.vertices) out<<"v "<<p.x<<' '<<p.y<<' '<<p.z<<'\n';
    for(const auto& f:m.faces) out<<"f "<<f[0]+1<<' '<<f[1]+1<<' '<<f[2]+1<<' '<<f[3]+1<<'\n';
    out.flush(); if(!out) throw std::runtime_error("Failed writing OBJ");
}
}
