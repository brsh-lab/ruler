#include "worker_qos.hpp"
#include "ou/nurbs_bounds.hpp"
#include <iostream>
#include <fstream>
#include <iomanip>
#include <stdexcept>
void report(std::ostream&o,const ou::SurfaceCoverage&r){o<<"{\"passed\":"<<(r.passed()?"true":"false")<<",\"queries\":"<<r.queries<<",\"covered\":"<<r.covered<<",\"violations\":"<<r.violations<<",\"unresolved\":"<<r.unresolved<<",\"largest_accepted_upper_bound_mm\":"<<r.largest_accepted_upper_bound_mm<<",\"largest_witness_mm\":"<<r.largest_witness_mm<<'}';}
int main(int argc,char**argv){
    ou::set_worker_qos();
    if(argc<7||argc>9){std::cerr<<"Usage: ou-nurbs-verify source.stl cage.obj tolerance-mm interpolate0or1 seam-iterations report.json [--coons-clamp] [--preserve-regular]\n";return 2;}try{bool coons=false,preserve_regular=false;
 for(int i=7;i<argc;++i){
  const std::string flag=argv[i];
  if(flag=="--coons-clamp")coons=true;
  else if(flag=="--preserve-regular")preserve_regular=true;
  else throw std::runtime_error("Unknown NURBS option: "+flag);
 }if(std::filesystem::exists(argv[6]))throw std::runtime_error("Report exists");std::string t=argv[3],seam=argv[5];std::size_t used;double tolerance=std::stod(t,&used);if(used!=t.size()||seam.empty()||seam.find_first_not_of("0123456789")!=std::string::npos)throw std::runtime_error("Invalid options");auto iterations=std::stoul(seam);if(iterations>40)throw std::runtime_error("Too many seam iterations");auto m=ou::read_obj(argv[2]);if(std::string(argv[4])=="1")m=ou::interpolating_limit_cage(m,16,coons);else if(std::string(argv[4])!="0")throw std::runtime_error("Invalid interpolation flag");auto n=ou::fit_limit_patches(m);if(iterations)ou::optimize_seam_planes(n,static_cast<unsigned>(iterations),coons,preserve_regular);auto r=ou::verify_nurbs_distance(ou::read_binary_stl(argv[1]),n,tolerance);std::ofstream o(argv[6]);o<<std::setprecision(12)<<"{\"method\":\"continuous bicubic convex-hull coverage and source triangle coverage using evaluated surface points and bicubic Taylor bounds\",\"floating_point_margin_mm\":1e-8,\"tolerance_mm\":"<<tolerance<<",\"both_directions_passed\":"<<(r.passed()?"true":"false")<<",\"source_to_nurbs\":";report(o,r.source_to_nurbs);o<<",\"nurbs_to_source\":";report(o,r.nurbs_to_source);o<<"}\n";o.flush();if(!o)throw std::runtime_error("Report write failed");
 std::cout<<"Continuous STL -> NURBS: "<<(r.source_to_nurbs.passed()?"PASS":r.source_to_nurbs.violations?"OUTSIDE TOLERANCE":"UNRESOLVED")
          <<"; violations "<<r.source_to_nurbs.violations<<", unresolved "<<r.source_to_nurbs.unresolved;
 if(r.source_to_nurbs.violations)std::cout<<", proven distance at least "<<r.source_to_nurbs.largest_witness_mm<<" mm";
 std::cout<<". NURBS -> STL: "<<(r.nurbs_to_source.passed()?"PASS":r.nurbs_to_source.violations?"OUTSIDE TOLERANCE":"UNRESOLVED")
          <<"; violations "<<r.nurbs_to_source.violations<<", unresolved "<<r.nurbs_to_source.unresolved<<".\n";
 return r.passed()?0:3;}catch(const std::exception&e){std::cerr<<"Error: "<<e.what()<<'\n';return 1;}}
