#include "worker_qos.hpp"
#include "ou/intersections.hpp"
#include <iostream>
#include <fstream>
#include <stdexcept>
#include <string>
int main(int argc,char**argv){
    ou::set_worker_qos();
    if(argc!=3){std::cerr<<"Usage: ou-check input.obj|input.stl report.json\nFloating-point nonadjacent triangle intersection diagnostic.\n";return 2;}
 try{if(std::filesystem::exists(argv[2]))throw std::runtime_error("Report exists");std::filesystem::path p=argv[1];ou::TriMesh mesh=p.extension()==".obj"?ou::triangulated(ou::read_obj(p)):ou::read_binary_stl(p);auto r=ou::nonadjacent_intersections(mesh);std::ofstream out(argv[2]);out<<"{\n\"diagnostic\":\"floating-point nonadjacent triangle intersections\",\n\"triangles\":"<<mesh.faces.size()<<",\n\"candidate_pairs\":"<<r.candidate_pairs<<",\n\"intersecting_pairs\":"<<r.intersecting_pairs<<",\n\"vertex_adjacent_pairs_excluded\":"<<r.skipped_vertex_adjacent_pairs<<",\n\"examples\":[";for(std::size_t i=0;i<r.examples.size();++i){if(i)out<<',';out<<'['<<r.examples[i][0]<<','<<r.examples[i][1]<<']';}out<<"]\n}\n";out.flush();if(!out)throw std::runtime_error("Report write failed");std::cout<<"Intersections: "<<r.intersecting_pairs<<" nonadjacent pairs, "<<r.candidate_pairs<<" tested candidate pairs.\n";return r.intersecting_pairs?3:0;}catch(const std::exception&e){std::cerr<<"Error: "<<e.what()<<'\n';return 1;}}
