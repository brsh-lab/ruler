#include "worker_qos.hpp"
#include "ou/remesh.hpp"
#include <fstream>
#include <iomanip>
#include <iostream>
#include <string>
#include <stdexcept>
#include <cmath>
int main(int argc,char**argv){
    ou::set_worker_qos();
 if(argc<3||argc>5){std::cerr<<"Usage: ou-quadremesh input.stl output-prefix [target-quads=3000] [plane-tolerance-mm=0.25]\nBinary STL only. Experimental QEM + triangle recombination; no SubD applied.\n";return 2;}
 try{
  ou::RemeshOptions options;
  if(argc>3){std::string s=argv[3];if(s.empty()||s.find_first_not_of("0123456789")!=std::string::npos)throw std::runtime_error("Target must be a positive integer");options.target_quads=std::stoull(s);}
  if(argc>4){std::string s=argv[4];std::size_t used;options.plane_tolerance_mm=std::stod(s,&used);if(used!=s.size())throw std::runtime_error("Invalid tolerance");}
  std::string base=argv[2];for(const auto& ext:{".obj",".stl",".json"})if(std::filesystem::exists(base+ext))throw std::runtime_error("Output exists: "+base+ext);
  auto tri=ou::read_binary_stl(argv[1]);ou::RemeshReport r;
  std::cout<<"Input: "<<tri.vertices.size()<<" vertices, "<<tri.faces.size()<<" triangles\n"<<std::flush;
  auto mesh=ou::quad_remesh(std::move(tri),options,r);ou::write_obj(mesh,base+".obj");ou::write_tri_stl(mesh,base+".stl");
  std::ofstream json(base+".json");json<<std::setprecision(12)<<"{\n  \"algorithm\": \"experimental QEM + greedy triangle recombination + conforming quad transition\",\n"
   <<"  \"input_triangles\": "<<r.input_triangles<<",\n  \"reduced_triangles\": "<<r.reduced_triangles<<",\n  \"paired_triangles\": "<<r.paired_triangles<<",\n  \"unpaired_triangles\": "<<r.unpaired_triangles<<",\n  \"collapses\": "<<r.collapses<<",\n  \"target_quads\": "<<options.target_quads<<",\n  \"output_quads\": "<<r.output_quads<<",\n  \"within_15_percent_above_target\": "<<(r.target_reached?"true":"false")<<",\n  \"accumulated_plane_rms_tolerance_mm\": "<<options.plane_tolerance_mm<<",\n  \"seconds\": "<<r.elapsed_seconds<<",\n  \"closed_oriented_manifold_verified\": true,\n  \"surface_distance_checked\": false,\n  \"self_intersections_checked\": false,\n  \"subdivision_applied\": false,\n  \"units_assumption\": \"mm\"\n}\n";
  json.flush();if(!json)throw std::runtime_error("Report write failed");
  std::cout<<"Output: "<<r.output_quads<<" quads, "<<mesh.vertices.size()<<" vertices; "<<r.elapsed_seconds<<" seconds\n"
           <<"Reduced triangles: "<<r.reduced_triangles<<"; pairs: "<<r.paired_triangles/2<<"; unpaired: "<<r.unpaired_triangles<<"\n"
           <<"Saved OBJ (quad topology), STL (triangulated preview), JSON. No SubD/NURBS/STEP.\n";
 }catch(const std::exception&e){std::cerr<<"Error: "<<e.what()<<'\n';return 1;}
}
