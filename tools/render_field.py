"""Small deterministic orthographic geometry renderer, stdlib only."""
import math,struct,zlib,sys,csv
from pathlib import Path
from check_remesh import stl,obj,sub,dot,norm,mul,mean

def cross(a,b):return (a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0])
def unit(a):return mul(a,1/norm(a))
def main():
 source,field_csv,destination=sys.argv[1:];tri=stl(source);v,f=[],[]
 w,h=1200,640;pixels=bytearray((23,27,34))*(w*h);depth=[-1e30]*(w*h)
 camera=unit((1,-1,.9));right=unit(cross((0,0,1),camera));up=cross(camera,right);light=unit((.3,-.8,1))
 points=[p for t in tri for p in t];center=tuple((min(p[k] for p in points)+max(p[k] for p in points))/2 for k in range(3))
 raw=[(dot(sub(p,center),right),dot(sub(p,center),up)) for p in points]
 scale=min(520/(max(p[0] for p in raw)-min(p[0] for p in raw)),540/(max(p[1] for p in raw)-min(p[1] for p in raw)))
 def project(p,panel):
  d=sub(p,center);return (300+panel*600+dot(d,right)*scale,320-dot(d,up)*scale,dot(d,camera))
 def raster(t,panel,color):
  pts=[project(p,panel) for p in t];a,b,c=pts
  den=(b[1]-c[1])*(a[0]-c[0])+(c[0]-b[0])*(a[1]-c[1])
  if abs(den)<1e-10:return
  n=cross(sub(t[1],t[0]),sub(t[2],t[0]));ln=norm(n)
  shade=.32+.68*abs(dot(mul(n,1/ln),light)) if ln else .4
  rgb=bytes(int(x*shade) for x in color)
  for y in range(max(0,math.floor(min(p[1] for p in pts))),min(h,math.ceil(max(p[1] for p in pts)))+0):
   for x in range(max(panel*600,math.floor(min(p[0] for p in pts))),min((panel+1)*600,math.ceil(max(p[0] for p in pts)))):
    u=((b[1]-c[1])*(x+.5-c[0])+(c[0]-b[0])*(y+.5-c[1]))/den
    vv=((c[1]-a[1])*(x+.5-c[0])+(a[0]-c[0])*(y+.5-c[1]))/den
    if u>=-1e-8 and vv>=-1e-8 and u+vv<=1+1e-8:
     z=u*a[2]+vv*b[2]+(1-u-vv)*c[2];idx=y*w+x
     if z>depth[idx]:depth[idx]=z;pixels[idx*3:idx*3+3]=rgb
 for t in tri:
  raster(t,0,(218,225,234));raster(t,1,(140,163,184))
 for face in f:
  for t in [(face[0],face[1],face[2]),(face[0],face[2],face[3])]:raster(tuple(v[i] for i in t),1,(110,188,221))
 for face in f:
  for i,a in enumerate(face):
   p=project(v[a],1);q=project(v[face[(i+1)%4]],1);steps=max(1,math.ceil(max(abs(p[0]-q[0]),abs(p[1]-q[1]))*1.5))
   for k in range(steps+1):
    t=k/steps;x=round(p[0]*(1-t)+q[0]*t);y=round(p[1]*(1-t)+q[1]*t);z=p[2]*(1-t)+q[2]*t
    if 600<=x<w and 0<=y<h:
     idx=y*w+x
     if z>=depth[idx]-.15:pixels[idx*3:idx*3+3]=bytes((15,42,55))
 # Cross glyphs show local directions only: these segments are NOT quad edges.
 selected={};glyph_count=0;spacing=2.5
 with open(field_csv) as stream:
  for row in csv.DictReader(stream):
   c=tuple(float(row[k]) for k in ('cx','cy','cz'));n=tuple(float(row[k]) for k in ('nx','ny','nz'))
   if dot(n,camera)<.12:continue
   cell=tuple(math.floor(x/spacing) for x in c);near=False
   for dx in (-1,0,1):
    for dy in (-1,0,1):
     for dz in (-1,0,1):
      for q in selected.get((cell[0]+dx,cell[1]+dy,cell[2]+dz),[]):
       if norm(sub(c,q))<spacing:near=True
   if near:continue
   selected.setdefault(cell,[]).append(c);glyph_count+=1
   for names in [('ux','uy','uz'),('vx','vy','vz')]:
    d=tuple(float(row[k]) for k in names);p=project(tuple(c[k]-d[k]*.85 for k in range(3)),1);q=project(tuple(c[k]+d[k]*.85 for k in range(3)),1)
    steps=max(1,math.ceil(max(abs(p[0]-q[0]),abs(p[1]-q[1]))*2))
    for j in range(steps+1):
     t=j/steps;x=round(p[0]*(1-t)+q[0]*t);y=round(p[1]*(1-t)+q[1]*t);z=p[2]*(1-t)+q[2]*t
     if 600<=x<w and 0<=y<h:
      idx=y*w+x
      if z>=depth[idx]-.2:pixels[idx*3:idx*3+3]=bytes((255,197,79))
 print('direction crosses rendered:',glyph_count)
 for y in range(h):pixels[(y*w+599)*3:(y*w+600)*3]=bytes((60,69,83))
 def chunk(tag,data):return struct.pack('>I',len(data))+tag+data+struct.pack('>I',zlib.crc32(tag+data)&0xffffffff)
 raw=b''.join(b'\0'+pixels[y*w*3:(y+1)*w*3] for y in range(h))
 Path(destination).write_bytes(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>2I5B',w,h,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(raw))+chunk(b'IEND',b''))
 print(destination)
if __name__=='__main__':main()
