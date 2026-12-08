#include "worker_qos.hpp"
#include "ou/patch.hpp"
#include <fstream>
#include <iomanip>
#include <iostream>
#include <string>
#include <stdexcept>
int main(int argc,char**argv){
    ou::set_worker_qos();
 if(argc!=8&&argc!=11){std::cerr<<"Usage: ou-patch input.stl output-prefix seedX seedY seedZ radius-mm spacing-mm [guideX guideY guideZ]\nOne open structured surface chart only; NOT a whole closed remesh.\n";return 2;}
 try{std::string base=argv[2];for(auto ext:{".obj",".json"})if(std::filesystem::exists(base+ext))throw std::runtime_error("Output exists");
  ou::PatchOptions options;double* args[]={&options.seed.x,&options.seed.y,&options.seed.z,&options.radius_mm,&options.spacing_mm,&options.guide_axis.x,&options.guide_axis.y,&options.guide_axis.z};
  for(int i=3;i<argc;++i){std::string s=argv[i];std::size_t used;*args[i-3]=std::stod(s,&used);if(used!=s.size())throw std::runtime_error("Invalid numeric argument");}
  auto input=ou::read_binary_stl(argv[1]);auto patch=ou::structured_patch(input,options);ou::write_obj(patch.mesh,base+".obj");auto r=patch.report;
  std::ofstream json(base+".json");json<<std::setprecision(12)<<"{\n\"stage\":\"local structured UV patch\",\n\"full_mesh_remesh\":false,\n\"closed_mesh\":false,\n\"subdivision_applied\":false,\n\"seed\":["<<options.seed.x<<','<<options.seed.y<<','<<options.seed.z<<"],\n\"guide_axis\":["<<options.guide_axis.x<<','<<options.guide_axis.y<<','<<options.guide_axis.z<<"],\n\"face_graph_radius_mm\":"<<options.radius_mm<<",\n\"nominal_spacing_mm\":"<<options.spacing_mm<<",\n\"source_chart_faces\":"<<r.source_faces<<",\n\"quads\":"<<r.quads<<",\n\"vertices\":"<<r.vertices<<",\n\"open_boundary_edges\":"<<r.boundary_edges<<",\n\"lift_conflicts\":"<<r.lift_conflicts<<",\n\"u_gradient_rms\":"<<r.u_gradient_rms<<",\n\"v_gradient_rms\":"<<r.v_gradient_rms<<",\n\"cg_iterations\":"<<r.cg_iterations<<",\n\"self_intersections_checked_3d\":false\n}\n";
  json.flush();if(!json)throw std::runtime_error("Could not write patch report");std::cout<<"Structured open patch: "<<r.quads<<" quads, "<<r.vertices<<" vertices, "<<r.boundary_edges<<" boundary edges; source chart "<<r.source_faces<<" triangles.\nCG "<<r.cg_iterations<<" iterations. Full mesh is unchanged.\n";
 }catch(const std::exception&e){std::cerr<<"Error: "<<e.what()<<'\n';return 1;}
}
