#include "ou/intersections.hpp"
#include <iostream>
#include <stdexcept>
void check(bool b,const char*s){if(!b)throw std::runtime_error(s);}
int main(){try{ou::TriMesh a{{{0,0,0},{2,0,0},{0,2,0},{.5,.5,-1},{.5,.5,1},{1.5,.5,0}},{{0,1,2},{3,4,5}}};check(ou::nonadjacent_intersections(a).intersecting_pairs==1,"transverse intersection");auto separate=a;for(int i=3;i<6;++i)separate.vertices[i].x+=10;check(ou::nonadjacent_intersections(separate).intersecting_pairs==0,"separated triangles");ou::TriMesh coplanar{{{0,0,0},{2,0,0},{0,2,0},{.2,.2,0},{1,.2,0},{.2,1,0}},{{0,1,2},{3,4,5}}};check(ou::nonadjacent_intersections(coplanar).intersecting_pairs==1,"coplanar containment");ou::TriMesh adjacent{{{0,0,0},{1,0,0},{1,1,0},{0,1,0}},{{0,1,2},{0,2,3}}};auto r=ou::nonadjacent_intersections(adjacent);check(r.intersecting_pairs==0&&r.skipped_vertex_adjacent_pairs==1,"adjacent triangles excluded explicitly");
 ou::TriMesh tiny{{{0,0,0},{.0001,0,0},{0,.0001,0},
                   {.0001,.00002,0},{.00002,.0001,0},{.0001,.0001,0}},
                  {{0,1,2},{3,4,5}}};
 check(ou::nonadjacent_intersections(tiny).intersecting_pairs==0,
       "small coplanar triangles with overlapping boxes remain distinguishable");
 ou::Mesh motion;
 motion.vertices={{0,-1,0},{0,1,0},{2,0,-1},{0,-2,0},
                  {1.4,-.04,0},{1.6,-.04,0},{1.6,.04,0},{1.4,.04,0}};
 motion.faces={{0,1,2,3},{4,5,6,7}};
 auto end=motion;
 end.vertices[2].z=1;
 check(ou::nonadjacent_intersections(ou::triangulated(motion)).intersecting_pairs==0 &&
       ou::nonadjacent_intersections(ou::triangulated(end)).intersecting_pairs==0,
       "both endpoints must be clear for a swept-only collision");
 ou::MeshMoveGuard guard(motion);
 check(!guard.try_move(2,end.vertices[2])&&motion.vertices[2].z==-1,
       "swept collision must reject without changing the mesh");
 check(!guard.try_move(2,{2,0,-.5},true)&&motion.vertices[2].z==-1,
       "recovery must reject a safe move that does not resolve a collision");
 check(guard.try_move(2,{2,0,-.5})&&motion.vertices[2].z==-.5,
       "a shorter safe move must be committed");
 auto folded=motion;
 folded.vertices[2].z=0;
 check(ou::nonadjacent_intersections(ou::triangulated(folded)).intersecting_pairs>0,
       "recovery fixture must start with a collision");
 ou::MeshMoveGuard recovery(folded);
 check(recovery.try_move(2,{2,0,-.5},true) &&
       ou::nonadjacent_intersections(ou::triangulated(folded)).intersecting_pairs==0,
       "recovery must commit a move that removes the collision");
 std::cout<<"PASS: transverse/coplanar intersections, separated triangles, explicit adjacency exclusion\n";}catch(const std::exception&e){std::cerr<<"FAIL: "<<e.what()<<'\n';return 1;}}
