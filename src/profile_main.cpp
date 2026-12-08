#include "worker_qos.hpp"
#include "ou/remesh.hpp"
#include "ou/nurbs.hpp"
#include "ou/intersections.hpp"
#include "ou/projection.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <stdexcept>

namespace {
using ou::Vec3;
using Complex=std::complex<double>;
constexpr int angles=36, slices=120;
constexpr double pi=3.14159265358979323846;
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double norm(Vec3 p){return std::sqrt(dot(p,p));}
Vec3 unit(Vec3 p){return p/norm(p);}

struct NormalCluster {Vec3 total{};double area{};};
Vec3 dominant_axis(const ou::TriMesh& mesh){
 std::map<std::array<int,3>,NormalCluster> bins;
 for(const auto& f:mesh.faces){
  auto n=cross(mesh.vertices[f[1]]-mesh.vertices[f[0]],mesh.vertices[f[2]]-mesh.vertices[f[0]]);
  const double a=norm(n);
  if(a<1e-14)continue;
  n=n/a;
  const double major=std::max({std::abs(n.x),std::abs(n.y),std::abs(n.z)});
  const double sign=std::abs(n.x)==major?n.x:std::abs(n.y)==major?n.y:n.z;
  if(sign<0)n=n*(-1);
  const std::array<int,3> key{int(std::lround(n.x*24)),int(std::lround(n.y*24)),int(std::lround(n.z*24))};
  auto& bin=bins[key];
  bin.total=bin.total+n*a;
  bin.area+=a;
 }
 if(bins.empty())throw std::runtime_error("No usable STL face normal");
 const auto strongest=std::max_element(bins.begin(),bins.end(),[](const auto& a,const auto& b){
  return a.second.area<b.second.area;
 });
 return unit(strongest->second.total);
}

using RadialGrid=std::array<std::array<double,angles>,slices>;
struct Sample {RadialGrid radius; Vec3 origin,axis,u,v; double dz{},z0{};};

Sample sample_outer_profile(const ou::TriMesh& mesh,Vec3 axis){
 const Vec3 seed=std::abs(axis.x)<.8?Vec3{1,0,0}:Vec3{0,1,0};
 const auto u=unit(seed-axis*dot(axis,seed)),v=cross(axis,u);
 const auto origin=mesh.vertices.front();
 std::vector<Vec3> p;
 Vec3 lo{INFINITY,INFINITY,INFINITY},hi{-INFINITY,-INFINITY,-INFINITY};
 for(auto q:mesh.vertices){
  const auto d=q-origin;
  const Vec3 r{dot(d,u),dot(d,v),dot(d,axis)};
  lo={std::min(lo.x,r.x),std::min(lo.y,r.y),std::min(lo.z,r.z)};
  hi={std::max(hi.x,r.x),std::max(hi.y,r.y),std::max(hi.z,r.z)};
  p.push_back(r);
 }
 const auto center=(lo+hi)*.5;
 const double dz=(hi.z-lo.z)/slices;
 if(!(dz>0))throw std::runtime_error("Zero extent along profile axis");
 Sample sample{};
 sample.origin=origin+u*center.x+v*center.y;
 sample.axis=axis;sample.u=u;sample.v=v;sample.dz=dz;sample.z0=lo.z+dz*.5;
 std::array<Vec3,angles> directions;
 for(int a=0;a<angles;++a)directions[a]={std::cos(2*pi*a/angles),std::sin(2*pi*a/angles),0};
 for(const auto& f:mesh.faces){
  std::array<Vec3,3> t{p[f[0]],p[f[1]],p[f[2]]};
  const auto first=std::max(0,int(std::ceil((std::min({t[0].z,t[1].z,t[2].z})-sample.z0)/dz)));
  const auto last=std::min(slices-1,int(std::floor((std::max({t[0].z,t[1].z,t[2].z})-sample.z0)/dz)));
  for(int z=first;z<=last;++z){
   const auto plane=sample.z0+z*dz;
   std::array<Vec3,2> cut;
   int count=0;
   for(int i=0;i<3;++i){
    const auto a=t[i],b=t[(i+1)%3];
    if((a.z<plane)==(b.z<plane))continue;
    cut[count++]=a+(b-a)*((plane-a.z)/(b.z-a.z))-center;
   }
   if(count!=2)continue;
   const auto e=cut[1]-cut[0];
   for(int a=0;a<angles;++a){
    const auto d=directions[a];
    const auto den=d.x*e.y-d.y*e.x;
    if(std::abs(den)<1e-14)continue;
    const auto s=(cut[0].x*d.y-cut[0].y*d.x)/den;
    if(s<0||s>1)continue;
    const auto r=(cut[0].x*e.y-cut[0].y*e.x)/den;
    sample.radius[z][a]=std::max(sample.radius[z][a],r);
   }
  }
 }
 return sample;
}

struct Signal {double score{},pitch{},depth{},coverage{},begin{},end{};int winding{};};

Signal detect(const Sample& sample){
 Signal best;
 // Scan overlapping axial windows so a flange or a thread runout does not mask
 // the periodic middle. Remove the mean/slope in each angular column.
 for(int width:{42,54,66,78,90}){
  for(int start=3;start+width<slices-3;start+=4){
   RadialGrid residual{};
   double mean_radius=0, variance=0, sum_squares=0;
   int hits=0;
   for(int a=0;a<angles;++a){
    double mean=0,slope=0,weight=0;
    for(int j=0;j<width;++j){
     const double r=sample.radius[start+j][a],x=j-(width-1)*.5;
     if(r>0)++hits;
     mean+=r;
     slope+=r*x;
     weight+=x*x;
    }
    mean/=width;slope/=weight;mean_radius+=mean/angles;
    for(int j=0;j<width;++j){
     const double value=sample.radius[start+j][a]-mean-slope*(j-(width-1)*.5);
     residual[j][a]=value;
     sum_squares+=value*value;
    }
   }
   const double coverage=double(hits)/(width*angles);
   if(coverage<.995||mean_radius<=0||sum_squares<1e-16)continue;
   for(int j=0;j<width;++j){
    double mean=0;
    for(int a=0;a<angles;++a)mean+=sample.radius[start+j][a]/angles;
    for(int a=0;a<angles;++a){
     const auto d=sample.radius[start+j][a]-mean;
     variance+=d*d;
    }
   }
   if(std::sqrt(variance/(width*angles))/mean_radius>.18)continue;
   for(double repeats=2.1;repeats<=7.;repeats+=.12){
    const double pitch=sample.dz*width/repeats;
    if(pitch<4*sample.dz)continue;
    std::array<Complex,angles> coefficients{};
    for(int j=0;j<width;++j){
     const auto basis=std::polar(1.,-2*pi*repeats*j/width);
     for(int a=0;a<angles;++a)coefficients[a]+=residual[j][a]*basis;
    }
    Complex ring{};
    for(auto c:coefficients)ring+=c;
    for(int order:{-3,-2,-1,1,2,3}){
     Complex helix{};
     for(int a=0;a<angles;++a)helix+=coefficients[a]*std::polar(1.,-2*pi*order*a/angles);
     if(std::abs(helix)<2.5*std::abs(ring))continue;
     const double count=double(width)*angles;
     const double score=std::min(1.,2*std::norm(helix)/(count*sum_squares));
     const double depth=4*std::abs(helix)/count;
     if(depth<mean_radius*.035||score<=best.score)continue;
     best={score,pitch,depth,coverage,sample.z0+start*sample.dz,
           sample.z0+(start+width-1)*sample.dz,order};
    }
   }
  }
 }
 return best;
}

void write_band(const Sample& sample,const Signal& signal,const std::filesystem::path& path,const std::filesystem::path* step,const ou::TriMesh& source){
 // Signed axial advance over one turn. Sampling with an integral number of
 // rows per pitch makes the 360-degree seam an index shift, not a duplicate.
 constexpr int rows_per_pitch=8;
 const int shift=-signal.winding*rows_per_pitch;
 const double row_step=signal.pitch/rows_per_pitch;
 const int rows=static_cast<int>(std::floor((signal.end-signal.begin)/row_step))+1;
 using Key=std::pair<int,int>;
 std::map<Key,Vec3> positions;
 for(int a=0;a<angles;++a){
  const double theta=2*pi*a/angles;
  const auto ray=sample.u*std::cos(theta)+sample.v*std::sin(theta);
  for(int row=-std::abs(shift);row<rows+std::abs(shift);++row){
   const double z=signal.begin+(row+double(shift)*a/angles)*row_step;
   if(z<signal.begin-1e-9||z>signal.end+1e-9)continue;
   const double axial=(z-sample.z0)/sample.dz;
   const auto lower=static_cast<int>(std::floor(axial));
   if(lower<0||lower+1>=slices)continue;
   const auto r0=sample.radius[lower][a],r1=sample.radius[lower+1][a];
   if(r0<=0||r1<=0)continue;
   const double r=r0+(r1-r0)*(axial-lower);
   positions[{a,row}]=sample.origin+sample.axis*z+ray*r;
  }
 }
 std::vector<std::array<Key,4>> faces;
 std::map<Key,std::size_t> ids;
 for(const auto& entry:positions){
  const auto key=entry.first;
  const auto [a,row]=key;
  const int b=(a+1)%angles, next_row=row+(b==0?shift:0);
  const std::array<Key,4> face{key,Key{b,next_row},Key{b,next_row+1},Key{a,row+1}};
  if(!std::all_of(face.begin(),face.end(),[&](auto k){return positions.count(k);}))continue;
  faces.push_back(face);
  for(auto k:face)ids.emplace(k,0);
 }
 if(faces.empty())throw std::runtime_error("No valid helical profile quads");
 std::ofstream out(path);
 out<<std::setprecision(12)<<"# Quadloom helical profile preview; open at axial ends\n";
 std::size_t index=0;
 for(auto& [keypoint,id]:ids){
  id=++index;
  const auto p=positions.at(keypoint);
  out<<"v "<<p.x<<' '<<p.y<<' '<<p.z<<'\n';
 }
 for(const auto& face:faces){
  out<<"f";
  for(auto k:face)out<<' '<<ids.at(k);
  out<<'\n';
 }
 out.flush();
 if(!out)throw std::runtime_error("Cannot write profile OBJ");
 if(step){
  auto angular_neighbor=[&](Key k,int offset){
   k.first+=offset;
   if(k.first<0){k.first+=angles;k.second-=shift;}
   if(k.first>=angles){k.first-=angles;k.second+=shift;}
   return k;
  };
  auto derivative=[&](Key k,Key previous,Key next){
   const auto here=positions.at(k);
   const auto before=positions.find(previous),after=positions.find(next);
   if(before!=positions.end()&&after!=positions.end())return (after->second-before->second)*.5;
   if(after!=positions.end())return after->second-here;
   if(before!=positions.end())return here-before->second;
   throw std::runtime_error("Profile is missing neighboring control points");
  };
  ou::PatchNetwork network;
  for(const auto& [key,id]:ids){(void)id;network.cage.vertices.push_back(positions.at(key));}
  for(const auto& face:faces){
   ou::BezierPatch patch{};
   ou::Quad quad;
   for(int corner=0;corner<4;++corner){
    const auto key=face[corner];
    const auto p=positions.at(key);
    const auto du=derivative(key,angular_neighbor(key,-1),angular_neighbor(key,1));
    const auto dv=derivative(key,{key.first,key.second-1},{key.first,key.second+1});
    const int u=(corner==1||corner==2)?3:0,v=corner>=2?3:0;
    const int su=u==0?1:-1,sv=v==0?1:-1;
    patch.control[4*v+u]=p;
    patch.control[4*v+u+su]=p+du*(su/3.);
    patch.control[4*(v+sv)+u]=p+dv*(sv/3.);
    patch.control[4*(v+sv)+u+su]=p+du*(su/3.)+dv*(sv/3.);
    quad[corner]=ids.at(key)-1;
   }
   network.cage.faces.push_back(quad);
   network.patches.push_back(patch);
  }
  const auto sampled=ou::triangulated(ou::tessellate(network,4,false));
  const auto intersections=ou::nonadjacent_intersections(sampled);
  if(intersections.intersecting_pairs)
   throw std::runtime_error("Intersecting triangles in the tessellated profile surface");
  ou::SourceSurface original(source);
  double max_distance=0;
  for(auto point:sampled.vertices)
   max_distance=std::max(max_distance,original.nearest(point).distance_mm);
  ou::write_open_step(network,*step);
  std::cout<<network.patches.size()<<" bicubic STEP surfaces, "
           <<sampled.faces.size()<<" diagnostic triangles, 0 nonadjacent intersections; "
           <<"sampled surface-to-STL max distance "<<max_distance<<" mm\n";
 }

}

void write_vec(std::ostream& out,Vec3 p){out<<'['<<p.x<<','<<p.y<<','<<p.z<<']';}
}

int main(int argc,char** argv){
    ou::set_worker_qos();
 if(argc<3||argc>5){std::cerr<<"Usage: ou-profile input.stl report.json [preview.obj [surface.step]]\n";return 2;}
 try{
  const auto mesh=ou::read_binary_stl(argv[1]);
  if(mesh.vertices.empty())throw std::runtime_error("Empty source mesh");
  const auto sample=sample_outer_profile(mesh,dominant_axis(mesh));
  const auto signal=detect(sample);
  const bool usable_fit=signal.score>=.62;
  std::ofstream out(argv[2]);
  out<<std::setprecision(12)<<"{\n  \"candidate\": \""<<(usable_fit?"usable_helical_estimate":"weak_helical_estimate")<<"\""
     <<",\n  \"axis_origin_mm\": ";write_vec(out,sample.origin);
  out<<",\n  \"axis_direction\": ";write_vec(out,sample.axis);
  out<<",\n  \"helical_score\": "<<signal.score
     <<",\n  \"pitch_estimate_mm\": "<<signal.pitch
     <<",\n  \"harmonic_peak_to_peak_mm\": "<<signal.depth
     <<",\n  \"angular_order\": "<<signal.winding
     <<",\n  \"radial_sample_coverage\": "<<signal.coverage
     <<",\n  \"sample_window_mm\": ["<<signal.begin<<','<<signal.end<<"]"
     <<",\n  \"axial_sample_start_mm\": "<<sample.z0
     <<",\n  \"axial_sample_step_mm\": "<<sample.dz
     <<",\n  \"angular_samples\": "<<angles
     <<",\n  \"radius_grid_mm\": [";
  for(int z=0;z<slices;++z){
   out<<(z?",\n    [":"\n    [");
   for(int a=0;a<angles;++a)out<<(a?",":"")<<sample.radius[z][a];
   out<<']';
  }
  out<<"\n  ]\n}\n";
  out.flush();
  if(!out)throw std::runtime_error("Cannot write profile report");
  if(argc>=4){
   if(!usable_fit){std::cerr<<"No convincing helical profile; preview skipped\n";return 3;}
   const std::filesystem::path step=argc==5?argv[4]:"";
   write_band(sample,signal,argv[3],argc==5?&step:nullptr,mesh);
  }
  return 0;
 }catch(const std::exception& e){std::cerr<<"Profile: "<<e.what()<<'\n';return 1;}
}
