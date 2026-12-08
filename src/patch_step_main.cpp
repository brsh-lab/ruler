#include "worker_qos.hpp"
#include "ou/intersections.hpp"
#include "ou/nurbs_bounds.hpp"
#include "ou/nurbs.hpp"
#include "ou/projection.hpp"

#include <cmath>
#include <fstream>
#include <iostream>
#include <stdexcept>

int main(int argc,char** argv){
    ou::set_worker_qos();
 if(argc!=5&&argc!=6){
  std::cerr<<"Usage: ou-patch-step cage.obj controls.txt source.stl output.step [layout.txt]\n";
  return 2;
 }
 try{
  ou::PatchNetwork network;
  network.cage=ou::read_obj(argv[1]);
  std::ifstream controls(argv[2]);
  network.patches.resize(network.cage.faces.size());
  for(auto& patch:network.patches)for(auto& p:patch.control)
   if(!(controls>>p.x>>p.y>>p.z)||!std::isfinite(p.x)||!std::isfinite(p.y)||!std::isfinite(p.z))
    throw std::runtime_error("Missing or invalid patch control coordinates");
  std::string extra;
  if(controls>>extra)throw std::runtime_error("Unexpected trailing patch data");
  constexpr unsigned steps=4;
  const auto diagnostic=ou::triangulated(ou::tessellate(network,steps));
  const auto collisions=ou::nonadjacent_intersections(diagnostic);
  for(const auto& pair:collisions.examples)std::cerr<<"Patch collision: "<<pair[0]/(2*steps*steps)<<" "<<pair[1]/(2*steps*steps)<<"\n";
  if(collisions.intersecting_pairs)throw std::runtime_error("Tessellated patches intersect: "+std::to_string(collisions.intersecting_pairs));
  const auto source=ou::read_binary_stl(argv[3]);
  ou::SourceSurface original(source);
  double max_distance=0;
  for(auto p:diagnostic.vertices)max_distance=std::max(max_distance,original.nearest(p).distance_mm);
  constexpr double tolerance=.10;
  const auto coverage=ou::verify_nurbs_distance(source,network,tolerance);
  std::cout<<"Source to patches unresolved "<<coverage.source_to_nurbs.unresolved
           <<"; patches to source unresolved "<<coverage.nurbs_to_source.unresolved<<"\n";
  if(!coverage.passed())throw std::runtime_error("Could not confirm the 0.10 mm bidirectional error bound");
  auto faces=network.patches.size();
  if(argc==6){
   std::ifstream layout(argv[5]);
   ou::ProfileLayout grid;
   if(!(layout>>grid.first>>grid.rows>>grid.columns))
    throw std::runtime_error("Missing grouped surface layout");
   faces=ou::write_grouped_profile_step(network,argv[4],grid);
  }else ou::write_step(network,argv[4]);
  std::cout<<"Two-direction STL deviation bounded by 0.10 mm\n";
  std::cout<<faces<<" CAD faces from "<<network.patches.size()<<" patches; 0 nonadjacent intersections on sampled shell; "
           <<"sampled surface-to-STL maximum "<<max_distance<<" mm\n";
 }catch(const std::exception& e){std::cerr<<e.what()<<'\n';return 1;}
}
