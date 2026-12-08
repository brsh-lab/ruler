#!/usr/bin/env python3
"""Experimental closed hybrid: spline sleeve in the middle, original STL ends."""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import subprocess
import tempfile

from check_remesh import stl, add, sub, mul, dot, norm, mean

ROOT = Path(__file__).resolve().parents[1]
TAU = 2 * math.pi


def cross(a, b):
    return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])


def unit(p):
    return mul(p, 1/norm(p))


def blend(a, b, t):
    return add(mul(a, 1-t), mul(b, t))


def slice_hit(a, b, z):
    # Always interpolate the same way for neighboring triangles.
    if a > b:
        a, b = b, a
    p = blend(a, b, (z-a[2])/(b[2]-a[2]))
    return (p[0], p[1], z)


def clip(triangle, plane, side):
    polygon = []
    for a,b in zip(triangle, triangle[1:]+triangle[:1]):
        inside_a = side*(a[2]-plane) >= 0
        inside_b = side*(b[2]-plane) >= 0
        if inside_a:
            polygon.append(a)
        if inside_a != inside_b:
            polygon.append(slice_hit(a,b,plane))
    return list(dict.fromkeys(polygon))


def angle(p):
    return math.atan2(p[1],p[0]) % TAU


def ray_radius(segments, theta):
    c,s=math.cos(theta),math.sin(theta)
    farthest=0.0
    for a,b in segments:
        dx,dy=b[0]-a[0],b[1]-a[1]
        divisor=c*dy-s*dx
        if abs(divisor)<1e-15:
            continue
        step=(a[0]*s-a[1]*c)/divisor
        if -1e-9<=step<=1+1e-9:
            farthest=max(farthest,(a[0]*dy-a[1]*dx)/divisor)
    if farthest<=0:
        raise ValueError("Section is not visible radially from profile axis")
    return farthest


def section(triangles,z):
    segments=[]
    for triangle in triangles:
        hits=[slice_hit(a,b,z) for a,b in zip(triangle,triangle[1:]+triangle[:1])
              if (a[2]<z)!=(b[2]<z)]
        if len(hits)==2:
            segments.append(hits)
    return segments


def split_curve(curve):
    a,b,c,d=curve
    ab,bc,cd=blend(a,b,.5),blend(b,c,.5),blend(c,d,.5)
    x,y=blend(ab,bc,.5),blend(bc,cd,.5)
    middle=blend(x,y,.5)
    return (a,ab,x,middle),(middle,y,cd,d)


def split_patch_angular(patch):
    rows=[split_curve(patch[j*4:j*4+4]) for j in range(4)]
    return [[p for row in rows for p in row[side]] for side in (0,1)]


def reconstruct(source, profile, output):
    info=json.loads(profile.read_text())
    lo,hi=info['sample_window_mm']
    pitch=info['pitch_estimate_mm']
    if not hi>lo or pitch<=0:
        raise ValueError("Expected usable cylindrical profile")
    origin,axis=info['axis_origin_mm'],unit(info['axis_direction'])
    seed=(1.,0.,0.) if abs(axis[0])<.8 else (0.,1.,0.)
    u=unit(sub(seed,mul(axis,dot(axis,seed))))
    v=cross(axis,u)
    def xyz(p):
        return add(origin,add(add(mul(u,p[0]),mul(v,p[1])),mul(axis,p[2])))
    def local(p):
        p=sub(p,origin)
        return dot(p,u),dot(p,v),dot(p,axis)

    triangles=[tuple(local(p) for p in t) for t in stl(source)]
    clipped=[]
    boundaries=[]
    for z,side in ((lo,-1),(hi,1)):
        outer=[p for t in triangles if len(p:=clip(t,z,side))>=3]
        segments=[(a,b) for p in outer for a,b in zip(p,p[1:]+p[:1]) if a[2]==b[2]==z]
        degree=defaultdict(int)
        for a,b in segments:
            degree[a]+=1
            degree[b]+=1
        if not degree or any(n!=2 for n in degree.values()):
            raise ValueError("Cut does not give a simple closed section")
        clipped.append(outer)
        boundaries.append((segments,dict((angle(p),p) for p in degree)))
    angles=sorted(set(boundaries[0][1]) | set(boundaries[1][1]) | {i*TAU/36 for i in range(36)})
    if any(b-a<1e-7 for a,b in zip(angles,angles[1:]+[angles[0]+TAU])):
        raise ValueError("Nearly coincident angular knots")
    count=max(8,math.ceil((hi-lo)*10/pitch))
    grid=[]
    for row in range(count+1):
        z=hi if row==count else lo+(hi-lo)*row/count
        segments,exact=boundaries[row//count] if row in (0,count) else (section(triangles,z),{})
        ring=[]
        for theta in angles:
            if theta in exact:
                ring.append(exact[theta])
            else:
                r=ray_radius(segments,theta)
                ring.append((r*math.cos(theta),r*math.sin(theta),z))
        grid.append(ring)

    # Split the original cut edges at every newly used seam vertex. The exposed
    # ends remain on the input triangles, including the socket and the flange.
    def expand(poly, ring, plane):
        result=[]
        for a,b in zip(poly,poly[1:]+poly[:1]):
            result.append(a)
            if a[2]!=plane or b[2]!=plane:
                continue
            d=sub(b,a)
            span=dot(d,d)
            extra=[]
            for q in ring:
                t=dot(sub(q,a),d)/span
                if 1e-9<t<1-1e-9 and norm(sub(q,blend(a,b,t)))<1e-8:
                    extra.append((t,q))
            result.extend(q for _,q in sorted(extra))
        return result

    vertices={}
    quads=[]
    controls=[]
    def emit(quad,patch):
        quads.append([vertices.setdefault(p,len(vertices)+1) for p in quad])
        controls.append(patch)
    def planar(polygon):
        center=mean(polygon)
        for j,p in enumerate(polygon):
            quad=[p,blend(p,polygon[(j+1)%len(polygon)],.5),center,
                  blend(p,polygon[j-1],.5)]
            patch=[blend(blend(quad[0],quad[1],a/3),blend(quad[3],quad[2],a/3),b/3)
                   for b in range(4) for a in range(4)]
            emit(quad,patch)
    # Use a triangle fan first for clipped polygons that include collinear
    # seam vertices. Each nondegenerate triangle then becomes three quads.
    for end in (0,1):
        for poly in clipped[end]:
            p=expand(poly,grid[end*count],(lo,hi)[end])
            center=mean(p)
            if len(p)==3:
                planar(p)
            else:
                for a,b in zip(p,p[1:]+p[:1]):
                    planar([a,b,center])

    first_spline=len(quads)

    # Angular chords on the cut rings match the untouched triangles exactly.
    # Inside the sleeve the axial derivatives fit through the original sections.
    def angular_tangent(row, column, left, right):
        points=grid[row]
        if row in (0,count):
            return sub(points[right],points[left])
        prev=(column-1)%len(angles)
        nxt=(column+1)%len(angles)
        before=(angles[column]-angles[prev])%TAU
        after=(angles[nxt]-angles[column])%TAU
        width=(angles[right]-angles[left])%TAU
        d0=mul(sub(points[column],points[prev]),1/before)
        d1=mul(sub(points[nxt],points[column]),1/after)
        # Use the nonuniform three-point derivative, scaled to this cell.
        return mul(add(mul(d0,after),mul(d1,before)),width/(before+after))

    for row in range(count):
        for a in range(len(angles)):
            b=(a+1)%len(angles)
            q=[grid[row][a],grid[row][b],grid[row+1][b],grid[row+1][a]]
            patch=[None]*16
            for corner,(j,k) in enumerate(((row,a),(row,b),(row+1,b),(row+1,a))):
                x=3 if corner in (1,2) else 0
                y=3 if corner>=2 else 0
                sx=1 if x==0 else -1
                sy=1 if y==0 else -1
                point=q[corner]
                du=angular_tangent(j,k,a,b)
                previous=max(j-1,0)
                following=min(j+1,count)
                dv=mul(sub(grid[following][k],grid[previous][k]),1/(following-previous))
                patch[y*4+x]=point
                patch[y*4+x+sx]=add(point,mul(du,sx/3))
                patch[(y+sy)*4+x]=add(point,mul(dv,sy/3))
                twist=mul(sub(angular_tangent(following,k,a,b),
                              angular_tangent(previous,k,a,b)),1/(following-previous))
                patch[(y+sy)*4+x+sx]=add(add(patch[y*4+x+sx],mul(dv,sy/3)),
                                         mul(twist,sx*sy/9))
            bottom,top=blend(q[0],q[1],.5),blend(q[3],q[2],.5)
            left,right=split_patch_angular(patch)
            emit([q[0],bottom,top,q[3]],left)
            emit([bottom,q[1],q[2],top],right)

    output.mkdir(parents=True,exist_ok=False)
    cage=output/'cage.obj'
    pts=output/'controls.txt'
    with cage.open('w') as out:
        for p in vertices:
            out.write('v '+' '.join(f'{x:.17g}' for x in xyz(p))+'\n')
        for f in quads:
            out.write('f '+' '.join(map(str,f))+'\n')
    with pts.open('w') as out:
        for patch in controls:
            out.write(' '.join(f'{x:.17g}' for p in patch for x in xyz(p))+'\n')
    layout=output/'layout.txt'
    layout.write_text(f'{first_spline} {count} {2*len(angles)}\n')
    subprocess.run([ROOT/'build/ou-patch-step',cage,pts,source,output/'surface.step',layout],check=True)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    parser.add_argument('--profile',type=Path,help='Reuse an existing profile report')
    parser.add_argument('output',type=Path)
    args=parser.parse_args()
    if args.profile is not None:
        reconstruct(args.source,args.profile,args.output)
    else:
        with tempfile.TemporaryDirectory(prefix='quadloom-profile-') as directory:
            profile=Path(directory)/'profile.json'
            subprocess.run([ROOT/'build/ou-profile',args.source,profile],check=True)
            reconstruct(args.source,profile,args.output)
            (args.output/'profile.json').write_bytes(profile.read_bytes())
