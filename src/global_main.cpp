#include "worker_qos.hpp"
#include "ou/global_remesh.hpp"
#include <iostream>
#include <optional>
#include <algorithm>
#include <fstream>
#include <iomanip>
#include <stdexcept>
#include <string>
int main(int argc,char**argv){
    ou::set_worker_qos();
    if(argc<3||argc>12){std::cerr<<"Usage: ou-global input.stl output-prefix [target-quads=6000] [cells-per-block=4] [relax-sweeps=10] [--flow] [--local-projection] [--scale-aware] [--fit-tolerance-mm=value] [--cage-obj=path]\nExperimental closed block atlas; quality verdict in JSON.\n";return 2;}
 try{std::string base=argv[2];for(auto ext:{".obj",".stl",".json"})if(std::filesystem::exists(base+ext))throw std::runtime_error("Output exists");ou::GlobalOptions options;
  std::optional<ou::Mesh> cage;
  for(int i=6;i<argc;++i){
   const std::string option=argv[i],prefix="--fit-tolerance-mm=";
   if(option=="--local-projection")options.local_projection=true;
   else if(option=="--flow")options.follow_flow=true;
   else if(option=="--scale-aware")options.scale_aware=true;
   else if(option.rfind(prefix,0)==0){
    const auto value=option.substr(prefix.size());
    std::size_t consumed=0;
    options.surface_tolerance_mm=std::stod(value,&consumed);
    if(consumed!=value.size())throw std::runtime_error("Invalid fit tolerance");
   }else if(option.rfind("--coarse-tolerance-mm=",0)==0){
    const auto value=option.substr(std::string("--coarse-tolerance-mm=").size());
    std::size_t consumed=0;
    options.plane_tolerance_mm=std::stod(value,&consumed);
    if(consumed!=value.size())throw std::runtime_error("Invalid coarse tolerance");
   }else if(option.rfind("--cage-obj=",0)==0){
    cage=ou::read_obj(option.substr(std::string("--cage-obj=").size()));
   }else throw std::runtime_error("Unknown option: "+option);
  }
  for(int i=3;i<std::min(argc,6);++i){std::string s=argv[i];if(s.empty()||s.find_first_not_of("0123456789")!=std::string::npos)throw std::runtime_error("Expected nonnegative integer option");auto n=std::stoull(s);if(i==3)options.target_quads=n;else if(i==4){if(n>12)throw std::runtime_error("Too many block cells");options.cells_per_block=static_cast<unsigned>(n);}else{if(n>100)throw std::runtime_error("Too many relaxation sweeps");options.relax_sweeps=static_cast<unsigned>(n);}}
  auto source=ou::read_binary_stl(argv[1]);auto result=ou::global_structured_remesh(source,options,cage?&*cage:nullptr);auto r=result.report;
  ou::write_obj(result.mesh,base+".obj");ou::write_tri_stl(result.mesh,base+".stl");std::ofstream out(base+".json");out<<std::setprecision(12)<<"{\n\"stage\":\"experimental shared-boundary closed block atlas\",\n\"closed_manifold_topology_verified\":true,\n\"global_quality_approved\":false,\n\"self_intersections_checked\":true,\n\"initial_intersections\":"<<r.initial_intersections<<",\n\"repair_moves\":"<<r.repair_moves<<",\n\"recovery_quads_initial\":"<<r.recovery_quads_initial<<",\n\"recovery_quads_cleared\":"<<r.recovery_quads_cleared<<",\n\"recovery_quads_remaining\":"<<r.recovery_quads_remaining<<",\n\"recovery_trials_rejected\":"<<r.recovery_trials_rejected<<",\n\"remaining_intersections\":"<<r.remaining_intersections<<",\n\"target_quads\":"<<options.target_quads<<",\n\"source_span_mm\":"<<r.source_span_mm<<",\n\"effective_fit_tolerance_mm\":"<<r.effective_fit_tolerance_mm<<",\n\"macro_quads\":"<<r.macro_quads<<",\n\"cells_per_block\":"<<options.cells_per_block<<",\n\"quads\":"<<r.quads<<",\n\"vertices\":"<<r.vertices<<",\n\"regular_vertices\":"<<r.regular_vertices<<",\n\"macro_rotations\":"<<r.macro_rotations<<",\n\"flow_guide_axis\":["<<r.guide_axis.x<<','<<r.guide_axis.y<<','<<r.guide_axis.z<<"],\n\"flow_samples\":"<<r.flow_samples<<",\n\"flow_kink_samples\":"<<r.flow_kink_samples<<",\n\"flow_p95_degrees\":"<<r.flow_p95_degrees<<",\n\"axis_samples\":"<<r.axis_samples<<",\n\"axis_p95_degrees\":"<<r.axis_p95_degrees<<",\n\"projection_limited_vertices\":"<<r.projection_limited_vertices<<",\n\"invalid_triangles\":"<<r.invalid_triangles<<",\n\"collision_rejected_moves\":"<<r.collision_rejected_moves<<",\n\"max_vertex_distance_mm\":"<<r.max_vertex_distance_mm<<",\n\"sampled_max_distance_mm\":"<<r.sampled_max_distance_mm<<",\n\"sampled_rms_distance_mm\":"<<r.sampled_rms_distance_mm<<",\n\"min_angle_degrees\":"<<r.min_angle_degrees<<",\n\"max_angle_degrees\":"<<r.max_angle_degrees<<",\n\"max_edge_aspect\":"<<r.max_edge_aspect<<",\n\"seconds\":"<<r.seconds<<"\n}\n";out.flush();if(!out)throw std::runtime_error("Global report write failed");std::cout<<"Closed atlas: "<<r.quads<<" quads / "<<r.macro_quads<<" blocks; regular vertices "<<r.regular_vertices<<"/"<<r.vertices<<".\nLimited projections: "<<r.projection_limited_vertices<<"; invalid triangles: "<<r.invalid_triangles<<"; sampled max distance: "<<r.sampled_max_distance_mm<<" mm.\nNot quality-approved until independent tests pass.\n";
 }catch(const ou::AtlasFaceBudgetExceeded& e){
  std::cerr<<"Error: "<<e.what()<<'\n';return 4;
 }catch(const std::exception&e){std::cerr<<"Error: "<<e.what()<<'\n';return 1;}}
