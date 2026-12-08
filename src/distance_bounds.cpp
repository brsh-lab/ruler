#include "ou/distance_bounds.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>
namespace ou {
namespace {double length(Vec3 p){return std::sqrt(p.x*p.x+p.y*p.y+p.z*p.z);}}
DirectedBound directed_distance_bound(const TriMesh&from,const TriMesh&to,double tolerance,std::size_t budget,unsigned depth_limit){
 if(!std::isfinite(tolerance)||tolerance<=1e-7||from.faces.empty()||depth_limit>20)throw std::runtime_error("Invalid distance bound input");
 SourceSurface target(to);DirectedBound report;const double margin=1e-8;
 struct Part {Vec3 a,b,c;unsigned depth;};
 std::size_t face_number=0;
 for(auto face:from.faces){auto face_id=face_number++;for(auto v:face)if(v>=from.vertices.size())throw std::runtime_error("Bad bound source index");std::vector<Part> stack{{from.vertices[face[0]],from.vertices[face[1]],from.vertices[face[2]],0}};
  while(!stack.empty()){auto t=stack.back();stack.pop_back();if(report.queries>=budget){report.unresolved_subtriangles+=stack.size()+1;stack.clear();break;}
   const std::array<Vec3,3> vertices{t.a,t.b,t.c};
   const std::array<double,3> lengths{length(t.a-t.b),length(t.b-t.c),length(t.c-t.a)};
   const auto longest=std::max_element(lengths.begin(),lengths.end())-lengths.begin();
   const auto a=vertices[longest],b=vertices[(longest+1)%3],c=vertices[(longest+2)%3];
   const auto middle=(a+b)/2;
   const auto centroid=(a+b+c)/3;
   const auto radius=[&](Vec3 point){return std::max({length(a-point),length(b-point),length(c-point)});};
   const auto center=radius(middle)<radius(centroid)?middle:centroid;
   const auto hit=target.nearest(center);
   const auto distance=hit.distance_mm;
   ++report.queries;
   report.largest_witness_mm=std::max(report.largest_witness_mm,distance);
   if(distance>tolerance+margin){
    ++report.violation_witnesses;
    if(report.violations.size()<32)report.violations.push_back({center,face_id,distance});
    stack.clear();
    break;
   }
   double upper=distance+radius(center);
   if(upper>tolerance-margin){
    // Distance to a single convex target triangle is bounded by its largest
    // vertex residual over the entire source subtriangle.
    double vertex_bound=0;
    for(const auto p:vertices)vertex_bound=std::max(vertex_bound,length(p-target.project_to_triangle(p,hit.triangle)));
    upper=std::min(upper,vertex_bound);
   }
   if(upper<=tolerance-margin){
    ++report.covered_subtriangles;
    report.largest_accepted_upper_bound_mm=std::max(report.largest_accepted_upper_bound_mm,upper);
    continue;
   }
   if(t.depth>=2*depth_limit){++report.unresolved_subtriangles;continue;}
   stack.push_back({a,middle,c,t.depth+1});
   stack.push_back({middle,b,c,t.depth+1});
  }
 }
 return report;
}
}
