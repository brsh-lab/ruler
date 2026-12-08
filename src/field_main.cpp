#include "worker_qos.hpp"
#include "ou/cross_field.hpp"
#include <fstream>
#include <iomanip>
#include <iostream>
#include <cmath>
#include <stdexcept>
int main(int argc,char**argv){
    ou::set_worker_qos();
 if(argc!=3&&argc!=6){std::cerr<<"Usage: ou-field input.stl output-prefix [guide-x guide-y guide-z]\nDiagnostic tangent directions only; not a quad mesh.\n";return 2;}
 try{std::string base=argv[2];for(auto ext:{".csv",".json"})if(std::filesystem::exists(base+ext))throw std::runtime_error("Output exists");
  ou::FieldOptions options;if(argc==6){double* vals[]={&options.guide_axis.x,&options.guide_axis.y,&options.guide_axis.z};for(int i=0;i<3;++i){std::size_t used;std::string s=argv[i+3];*vals[i]=std::stod(s,&used);if(used!=s.size())throw std::runtime_error("Invalid guide axis");}}
  auto mesh=ou::read_binary_stl(argv[1]);auto field=ou::solve_cross_field(mesh,options);
  std::ofstream csv(base+".csv");csv<<std::setprecision(17)<<"face,cx,cy,cz,nx,ny,nz,ux,uy,uz,vx,vy,vz\n";
  for(std::size_t i=0;i<field.samples.size();++i){auto s=field.samples[i];csv<<i;for(auto p:{s.center,s.normal,s.u,s.v})csv<<','<<p.x<<','<<p.y<<','<<p.z;csv<<'\n';}
  auto r=field.report;std::ofstream json(base+".json");json<<std::setprecision(12)<<"{\n\"stage\":\"diagnostic fourfold tangent direction field only\",\n\"quad_mesh_generated\":false,\n\"global_parameterization_solved\":false,\n\"guide_axis\":["<<options.guide_axis.x<<','<<options.guide_axis.y<<','<<options.guide_axis.z<<"],\n\"faces\":"<<r.faces<<",\n\"sweeps\":"<<r.sweeps<<",\n\"initial_energy\":"<<r.initial_energy<<",\n\"final_energy\":"<<r.final_energy<<",\n\"mean_mismatch_degrees\":"<<r.mean_mismatch_degrees<<",\n\"p95_mismatch_degrees\":"<<r.p95_mismatch_degrees<<"\n}\n";
  csv.flush();json.flush();if(!csv||!json)throw std::runtime_error("Field output write failed");std::cout<<"Field on "<<r.faces<<" faces. Energy "<<r.initial_energy<<" -> "<<r.final_energy<<"; mean mismatch "<<r.mean_mismatch_degrees<<" degrees. Diagnostic only.\n";
 }catch(const std::exception&e){std::cerr<<"Error: "<<e.what()<<'\n';return 1;}
}
