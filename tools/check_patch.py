"""Independent topology/shape check for an OPEN local structured patch."""
import json,math,sys
from pathlib import Path
from check_remesh import obj,stl,BVH,sub,dot,norm,mean,stats

def main():
 source,mesh,destination=sys.argv[1:];v,f=obj(mesh);assert f and all(len(q)==4 for q in f)
 edges={};adj=[set() for _ in v];angles=[];aspects=[]
 for fi,q in enumerate(f):
  lengths=[]
  for j,a in enumerate(q):
   b=q[(j+1)%4];edges.setdefault(tuple(sorted((a,b))),[]).append((fi,a,b));adj[a].add(b);adj[b].add(a)
   u=sub(v[b],v[a]);w=sub(v[q[j-1]],v[a]);lengths.append(norm(u));angles.append(math.degrees(math.acos(max(-1,min(1,dot(u,w)/(norm(u)*norm(w)))))))
  aspects.append(max(lengths)/min(lengths))
 boundary=set();boundary_degree={}
 for e,uses in edges.items():
  assert len(uses) in (1,2)
  if len(uses)==2:assert uses[0][1:]==uses[1][1:][::-1]
  else:
   for i in e:boundary.add(i);boundary_degree[i]=boundary_degree.get(i,0)+1
 assert all(n==2 for n in boundary_degree.values())
 seen=set();stack=[0]
 while stack:
  i=stack.pop()
  if i not in seen:seen.add(i);stack.extend(adj[i]-seen)
 assert len(seen)==len(v);euler=len(v)-len(edges)+len(f);assert euler==1
 interior=set(range(len(v)))-boundary;assert all(len(adj[i])==4 for i in interior)
 tree=BVH(stl(source));triangles=[tuple(v[i] for i in t) for q in f for t in [(q[0],q[1],q[2]),(q[0],q[2],q[3])]]
 vertices=[math.sqrt(tree.distance2(p)) for p in v];surface=[math.sqrt(tree.distance2(mean(t))) for t in triangles]
 report={'stage':'OPEN structured local patch; not whole bone','quads':len(f),'vertices':len(v),'boundary_edges':sum(len(u)==1 for u in edges.values()),'interior_vertices':len(interior),'all_interior_vertices_valence_4':True,'euler_characteristic':euler,'connected':True,'all_faces_quads':True,'corner_angle_min_deg':min(angles),'corner_angle_max_deg':max(angles),'edge_aspect_max':max(aspects),'edge_aspect_p95':sorted(aspects)[int(.95*(len(aspects)-1))],'vertices_to_source':stats(vertices),'triangle_centroids_to_source':stats(surface),'distance_is_sampled_not_certified':True,'self_intersections_checked_3d':False}
 Path(destination).write_text(json.dumps(report,indent=2));print(json.dumps(report,indent=2))
if __name__=='__main__':main()
