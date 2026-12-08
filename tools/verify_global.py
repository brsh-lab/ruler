"""Experimental acceptance gate. Heavy geometric checks execute in our C++ tools.
No CAD or NURBS validation is claimed. Output JSON identifies exact input hashes.
"""
import hashlib,json,math,subprocess,sys
from pathlib import Path
from check_remesh import obj,stl,sub,dot,norm

SOFT_QUAD_CHECKS = {
    "minimum_angle_15_degrees",
    "maximum_angle_170_degrees",
    "maximum_edge_ratio_8",
}

def cross(a,b):return (a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0])
def signed_volume(triangles, origin):
 return math.fsum(dot(sub(a,origin),cross(sub(b,origin),sub(c,origin)))
                  for a,b,c in triangles)/6

def topology(v,faces):
 edges={};adj=[set() for _ in v]
 for fi,f in enumerate(faces):
  assert len(set(f))==len(f)
  for j,a in enumerate(f):
   b=f[(j+1)%len(f)];edges.setdefault(tuple(sorted((a,b))),[]).append((a,b));adj[a].add(b);adj[b].add(a)
 volume=signed_volume(((v[f[0]],v[f[j]],v[f[j+1]]) for f in faces for j in range(1,len(f)-1)),v[0]) if v else 0
 closed=all(len(u)==2 and u[0]==u[1][::-1] for u in edges.values())
 seen=set();components=0
 for start in range(len(v)):
  if start in seen:continue
  components+=1;stack=[start]
  while stack:
   i=stack.pop()
   if i not in seen:seen.add(i);stack.extend(adj[i]-seen)
 return {'closed_oriented_edges':closed,'vertices':len(v),'faces':len(faces),'edges':len(edges),'euler':len(v)-len(edges)+len(faces),'components':components,'signed_volume_mm3':volume}

def stl_topology(source):
 src_vertices=[];src_ids={};src_faces=[]
 for t in stl(source):
  f=[]
  for p in t:
   if p not in src_ids:src_ids[p]=len(src_vertices);src_vertices.append(p)
   f.append(src_ids[p])
  src_faces.append(tuple(f))
 return topology(src_vertices,src_faces)

def main():
 if len(sys.argv)!=5:raise SystemExit('usage: verify_global.py source.stl candidate.obj tolerance-mm new-report-prefix')
 source,candidate,tolerance,prefix=sys.argv[1:];tol=float(tolerance);prefix=Path(prefix);root=Path(__file__).resolve().parents[1]
 names={kind:Path(str(prefix)+'_'+kind+'.json') for kind in ['bounds','intersections','source_intersections','acceptance']}
 if any(p.exists() for p in names.values()):raise SystemExit('Report exists; choose a new prefix')
 v,f=obj(candidate);a=stl_topology(source);b=topology(v,f)
 angles=[];ratios=[];nonconvex=0
 for face in f:
  if len(face)!=4:raise SystemExit('Candidate is not all quad')
  p=[v[i] for i in face];normal=tuple(x+y for x,y in zip(cross(sub(p[1],p[0]),sub(p[2],p[0])),cross(sub(p[2],p[0]),sub(p[3],p[0]))))
  lengths=[];bad=False
  for j in range(4):
   e=sub(p[(j+1)%4],p[j]);prev=sub(p[j-1],p[j]);le,lp=norm(e),norm(prev)
   if min(le,lp)<1e-12:raise SystemExit('Degenerate candidate edge')
   angles.append(math.degrees(math.acos(max(-1,min(1,dot(e,prev)/(le*lp))))));lengths.append(le)
   if dot(cross(tuple(-x for x in prev),e),normal)<=0:bad=True
  nonconvex+=bad;ratios.append(max(lengths)/min(lengths))
 statuses={}
 for kind,cmd in [
  ('bounds',[str(root/'build/ou-bounds'),source,candidate,str(tol),str(names['bounds'])]),
  ('intersections',[str(root/'build/ou-check'),candidate,str(names['intersections'])]),
  ('source_intersections',[str(root/'build/ou-check'),source,str(names['source_intersections'])])]:
  proc=subprocess.run(cmd,text=True,capture_output=True);print(proc.stdout.strip(),flush=True)
  if proc.returncode not in (0,3):raise RuntimeError(proc.stderr or f'{kind} tool failed')
  statuses[kind]=json.loads(names[kind].read_text())
 quality={'min_angle_degrees':min(angles),'max_angle_degrees':max(angles),'max_edge_ratio':max(ratios),'nonconvex_quads':nonconvex}
 checks={'closed_oriented_source':a['closed_oriented_edges'],'closed_oriented_candidate':b['closed_oriented_edges'],'component_count_preserved':a['components']==b['components'],'euler_characteristic_preserved':a['euler']==b['euler'],'volume_orientation_preserved':a['signed_volume_mm3']>0 and b['signed_volume_mm3']>0,'convex_quad_corners':nonconvex==0,'minimum_angle_15_degrees':min(angles)>=15,'maximum_angle_170_degrees':max(angles)<=170,'maximum_edge_ratio_8':max(ratios)<=8,'both_direction_tolerance_bound':statuses['bounds']['both_directions_passed'],'no_nonadjacent_candidate_intersections':statuses['intersections']['intersecting_pairs']==0,'no_nonadjacent_source_intersections':statuses['source_intersections']['intersecting_pairs']==0}
 failed_checks = [name for name, passed in checks.items() if not passed]
 hard_failures = [name for name in failed_checks if name not in SOFT_QUAD_CHECKS]
 quad_warnings = [name for name in failed_checks if name in SOFT_QUAD_CHECKS]
 report={'stage':'experimental finite-quad-surface geometric gate','passed':not hard_failures,'tolerance_mm':tol,'checks':checks,'hard_failures':hard_failures,'quad_warnings':quad_warnings,'source':a,'candidate':b,'quality':quality,'source_sha256':hashlib.sha256(Path(source).read_bytes()).hexdigest(),'candidate_sha256':hashlib.sha256(Path(candidate).read_bytes()).hexdigest(),'limits':['floating-point checks with reported numerical margin','intersection check excludes pairs sharing mesh vertices','bound applies to finite triangulated quad surface, not future NURBS','this is not a certified CAD or clinical validation']}
 names['acceptance'].write_text(json.dumps(report,indent=2));print(json.dumps(report,indent=2));return 0 if report['passed'] else 3
if __name__=='__main__':raise SystemExit(main())
