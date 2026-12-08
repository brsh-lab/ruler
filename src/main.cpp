#include "worker_qos.hpp"
#include "ou/surface.hpp"
#include <iostream>
#include <stdexcept>
#include <string>
#include <filesystem>
int main(int argc,char** argv) {
    ou::set_worker_qos();
    if(argc<3||argc>5) {
        std::cerr<<"Usage: ou-surface INPUT.obj OUTPUT.obj [levels=2] [cage|limit]\n"
                   "Closed, oriented quad OBJ only. Coordinates are interpreted as millimetres.\n";
        return 2;
    }
    try {
        auto input=std::filesystem::absolute(argv[1]).lexically_normal();
        auto output=std::filesystem::absolute(argv[2]).lexically_normal();
        if(input==output || (std::filesystem::exists(output)&&std::filesystem::equivalent(input,output)))
            throw std::runtime_error("Input and output must be different files");
        if(std::filesystem::exists(output)) throw std::runtime_error("Output exists; choose a new path");
        unsigned levels=2;
        if(argc>=4) {
            std::string s=argv[3];
            if(s.empty()||s.find_first_not_of("0123456789")!=std::string::npos)
                throw std::runtime_error("Levels must be an integer from 0 to 8");
            auto n=std::stoul(s); if(n>8) throw std::runtime_error("Levels must be 0..8");
            levels=static_cast<unsigned>(n);
        }
        std::string mode=argc==5?argv[4]:"limit";
        if(mode!="cage"&&mode!="limit") throw std::runtime_error("Mode must be cage or limit");
        auto mesh=ou::read_obj(input);
        std::cout<<"Input: "<<mesh.vertices.size()<<" vertices, "<<mesh.faces.size()<<" quads\n";
        mesh=ou::refine(std::move(mesh),levels);
        if(mode=="limit") mesh.vertices=ou::limit_positions(mesh);
        ou::write_obj(mesh,output);
        std::cout<<"Output: "<<mesh.vertices.size()<<" vertices, "<<mesh.faces.size()<<" quads\n"
                 <<"Mode: "<<mode<<"; mm. SubD tessellation only; NURBS/STEP not implemented.\n";
    } catch(const std::exception& e) { std::cerr<<"Error: "<<e.what()<<'\n'; return 1; }
}
