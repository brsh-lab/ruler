"""Independent stdlib check: topology and sampled bidirectional surface distance.
Not a certified Hausdorff bound, tolerance guarantee, or intersection test.
"""
import json,math,struct,sys,time
from pathlib import Path

def add(a,b):return tuple(x+y for x,y in zip(a,b))
def sub(a,b):return tuple(x-y for x,y in zip(a,b))
def mul(a,s):return tuple(x*s for x in a)
def dot(a,b):return sum(x*y for x,y in zip(a,b))
def norm(a):return math.sqrt(dot(a,a))
def mean(ps):return tuple(sum(p[k] for p in ps)/len(ps) for k in range(3))
def stl(path):
 data=Path(path).read_bytes()
 if len(data)<84 or len(data)!=84+50*struct.unpack_from('<I',data,80)[0]:
  raise ValueError('Expected a complete binary STL')
 n=struct.unpack_from('<I',data,80)[0]
 return [tuple(tuple(struct.unpack_from('<3f',data,84+50*i+12+12*j)) for j in range(3)) for i in range(n)]
def obj(path):
 v=[];f=[]
 for line in Path(path).read_text().splitlines():
  a=line.split()
  if a and a[0]=='v':v.append(tuple(map(float,a[1:4])))
  if a and a[0]=='f':f.append(tuple(int(x)-1 for x in a[1:]))
 return v,f

def point_triangle(p,t):
 a,b,c=t;ab=sub(b,a);ac=sub(c,a);ap=sub(p,a);d1=dot(ab,ap);d2=dot(ac,ap)
 if d1<=0 and d2<=0:return dot(ap,ap)
 bp=sub(p,b);d3=dot(ab,bp);d4=dot(ac,bp)
 if d3>=0 and d4<=d3:return dot(bp,bp)
 vc=d1*d4-d3*d2
 if vc<=0 and d1>=0 and d3<=0:
  q=add(a,mul(ab,d1/(d1-d3)));return dot(sub(p,q),sub(p,q))
 cp=sub(p,c);d5=dot(ab,cp);d6=dot(ac,cp)
 if d6>=0 and d5<=d6:return dot(cp,cp)
 vb=d5*d2-d1*d6
 if vb<=0 and d2>=0 and d6<=0:
  q=add(a,mul(ac,d2/(d2-d6)));return dot(sub(p,q),sub(p,q))
 va=d3*d6-d5*d4
 if va<=0 and d4-d3>=0 and d5-d6>=0:
  q=add(b,mul(sub(c,b),(d4-d3)/((d4-d3)+(d5-d6))));return dot(sub(p,q),sub(p,q))
 den=va+vb+vc
 if abs(den)<1e-25:return min(dot(sub(p,x),sub(p,x)) for x in t)
 q=add(a,add(mul(ab,vb/den),mul(ac,vc/den)));return max(0,dot(sub(p,q),sub(p,q)))

class BVH:
 def __init__(self,triangles):
  self.lo=tuple(min(p[k] for t in triangles for p in t) for k in range(3))
  self.hi=tuple(max(p[k] for t in triangles for p in t) for k in range(3))
  self.triangles=None;self.children=None
  if len(triangles)<=10:self.triangles=triangles
  else:
   k=max(range(3),key=lambda k:self.hi[k]-self.lo[k]);triangles=sorted(triangles,key=lambda t:sum(p[k] for p in t));h=len(triangles)//2
   self.children=(BVH(triangles[:h]),BVH(triangles[h:]))
 def lower(self,p):return sum(max(lo-x,0,x-hi)**2 for x,lo,hi in zip(p,self.lo,self.hi))
 def distance2(self,p,best=float('inf')):
  if self.lower(p)>best:return best
  if self.triangles:
   for t in self.triangles:best=min(best,point_triangle(p,t))
  else:
   children=sorted(self.children,key=lambda n:n.lower(p))
   for c in children:best=c.distance2(p,best)
  return best

def stats(values):
 values=sorted(values);return {'samples':len(values),'max_mm':max(values),'p95_mm':values[int(.95*(len(values)-1))],'rms_mm':math.sqrt(sum(x*x for x in values)/len(values))}

def main():
 src,out,report_path=sys.argv[1:];start=time.monotonic();tri=stl(src);v,f=obj(out)
 assert all(len(face)==4 for face in f)
 edges={};valence=[set() for _ in v];aspect=[];angles=[]
 for fi,face in enumerate(f):
  lengths=[]
  for j,a in enumerate(face):
   b=face[(j+1)%4];edges.setdefault(tuple(sorted((a,b))),[]).append((fi,a,b));valence[a].add(b);valence[b].add(a)
   e=sub(v[b],v[a]);prev=sub(v[face[j-1]],v[a]);lengths.append(norm(e));angles.append(math.degrees(math.acos(max(-1,min(1,dot(e,prev)/(norm(e)*norm(prev)))))))
  aspect.append(max(lengths)/min(lengths))
 assert all(len(u)==2 and u[0][1:]==u[1][1:][::-1] for u in edges.values())
 out_tri=[tuple(v[i] for i in t) for face in f for t in [(face[0],face[1],face[2]),(face[0],face[2],face[3])]]
 print('Building independent distance trees...',flush=True);source_tree=BVH(tri);out_tree=BVH(out_tri)
 output_samples=v+[mean(t) for t in out_tri]
 step=max(1,len(tri)//4096);source_samples=[mean(t) for t in tri[::step]]
 print('Measuring output -> source...',flush=True);forward=[math.sqrt(source_tree.distance2(p)) for p in output_samples]
 print('Measuring source -> output...',flush=True);reverse=[math.sqrt(out_tree.distance2(p)) for p in source_samples]
 hist={str(n):sum(len(x)==n for x in valence) for n in sorted(set(map(len,valence)))}
 report={'all_faces_quads':True,'vertices':len(v),'quads':len(f),'edges':len(edges),'euler_characteristic':len(v)-len(edges)+len(f),'closed_oriented_edge_manifold':True,'vertex_valence_histogram':hist,'regular_valence_4_percent':100*hist.get('4',0)/len(v),'edge_length_aspect_max':max(aspect),'edge_length_aspect_p95':sorted(aspect)[int(.95*len(aspect))],'corner_angle_min_deg':min(angles),'corner_angle_max_deg':max(angles),'output_to_source':stats(forward),'source_to_output':stats(reverse),'comparison':'sampled point-to-triangle distances to STL previews; not certified Hausdorff','self_intersections_checked':False,'subdivision_applied':False,'seconds':time.monotonic()-start}
 Path(report_path).write_text(json.dumps(report,indent=2));print(json.dumps(report,indent=2))
if __name__=='__main__':main()
