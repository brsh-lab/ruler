#!/usr/bin/env python3
"""Experimental structured quad preview for a blind axial socket."""
import argparse
import json
import math
from pathlib import Path

from check_remesh import add, dot, mul, stl, sub
from profile_solid import cross, section, unit, TAU


def crossings(segments, theta):
    c,s=math.cos(theta),math.sin(theta)
    radii=[]
    for a,b in segments:
        dx,dy=b[0]-a[0],b[1]-a[1]
        divisor=c*dy-s*dx
        if abs(divisor)<1e-14:
            continue
        t=(a[0]*s-a[1]*c)/divisor
        r=(a[0]*dy-a[1]*dx)/divisor
        if -1e-9<=t<=1+1e-9 and r>0:
            radii.append(r)
    unique=[]
    for r in sorted(radii):
        if not unique or r-unique[-1]>1e-7:
            unique.append(r)
    return unique


def axial_hits(triangles, x, y):
    roots=[]
    for a,b,c in triangles:
        u,v=sub(b,a),sub(c,a)
        d=u[0]*v[1]-u[1]*v[0]
        if abs(d)<1e-14:
            continue
        p,q=x-a[0],y-a[1]
        s,t=(p*v[1]-q*v[0])/d,(u[0]*q-u[1]*p)/d
        if min(s,t)>=-1e-8 and s+t<=1+1e-8:
            roots.append(a[2]+s*u[2]+t*v[2])
    return sorted(roots)


def build(source, profile, output):
    settings=json.loads(profile.read_text())
    origin=settings['axis_origin_mm']
    axis=unit(settings['axis_direction'])
    seed=(1.,0.,0.) if abs(axis[0])<.8 else (0.,1.,0.)
    u=unit(sub(seed,mul(axis,dot(axis,seed))))
    v=cross(axis,u)

    def local(point):
        p=sub(point,origin)
        return dot(p,u),dot(p,v),dot(p,axis)

    def world(p):
        return add(origin,add(add(mul(u,p[0]),mul(v,p[1])),mul(axis,p[2])))

    triangles=[tuple(local(p) for p in tri) for tri in stl(source)]
    lo=min(p[2] for t in triangles for p in t)
    hi=max(p[2] for t in triangles for p in t)
    # Choose the blind bore side by the first intersection of the axis,
    # then express all processing with the mouth at the low axial end.
    roots=axial_hits(triangles,0.,0.)
    if len(roots)<2:
        raise ValueError("Expected an axial blind socket with a closed back face")
    reversed_axis=hi-roots[-1]>roots[0]-lo
    if reversed_axis:
        v,axis=mul(v,-1),mul(axis,-1)
        triangles=[tuple((x,-y,-z) for x,y,z in t) for t in triangles]
        lo,hi=-hi,-lo
        roots=sorted(-z for z in roots)
    floor=roots[0]

    n=12
    perimeter=([(i,0) for i in range(n)]+[(n,i) for i in range(n)]+
               [(i,n) for i in range(n,0,-1)]+[(0,i) for i in range(n,0,-1)])
    def square_angle(i,j):
        return math.atan2(2*j/n-1,2*i/n-1)%TAU

    angles=[square_angle(i,j) for i,j in perimeter]
    dz=(floor-lo)/80
    rings=[]
    for row in range(1,80):
        z=lo+row*dz
        segments=section(triangles,z)
        samples=[crossings(segments,a) for a in angles]
        if all(len(p)==2 and p[0]<p[1] for p in samples):
            rings.append((row,z,[r[0] for r in samples]))
    runs=[]
    for ring in rings:
        if not runs or ring[0]!=runs[-1][-1][0]+1:
            runs.append([])
        runs[-1].append(ring)
    usable=max(runs,key=len,default=[])
    if len(usable)<15:
        raise ValueError("No stable wall interval on every angular sample")
    chosen=[usable[round(i*(len(usable)-1)/9)] for i in range(10)]
    vertices=[]
    faces=[]
    size=len(angles)
    for _,z,radii in chosen:
        for theta,r in zip(angles,radii):
            vertices.append((r*math.cos(theta),r*math.sin(theta),z))
    for j in range(len(chosen)-1):
        for i in range(size):
            k=(i+1)%size
            faces.append((j*size+i,(j+1)*size+i,(j+1)*size+k,j*size+k))

    floor_ids={(i,j):(len(chosen)-1)*size+k for k,(i,j) in enumerate(perimeter)}
    _,rim_z,rim=chosen[-1]
    segments=section(triangles,rim_z)
    for j in range(1,n):
        for i in range(1,n):
            a,b=2*i/n-1,2*j/n-1
            t=max(abs(a),abs(b))
            theta=square_angle(i,j)
            r=crossings(segments,theta)[0]*t
            x,y=r*math.cos(theta),r*math.sin(theta)
            # Fit the back from the source, with a narrow transition to the
            # deepest complete wall ring. No STL vertices define this grid.
            hits=[z for z in axial_hits(triangles,x,y) if z>=rim_z-1e-7]
            if not hits:
                raise ValueError("No STL back face below a socket sample")
            z=hits[0]
            t_blend=max(0.,(t-.66)/.34)
            z=z+(rim_z-z)*(t_blend*t_blend*(3-2*t_blend))
            floor_ids[i,j]=len(vertices)
            vertices.append((x,y,z))
    for j in range(n):
        for i in range(n):
            faces.append(tuple(floor_ids[p] for p in ((i,j),(i,j+1),(i+1,j+1),(i+1,j))))
    with output.open('x') as out:
        for p in vertices:
            out.write('v '+' '.join(f'{x:.17g}' for x in world(p))+'\n')
        for f in faces:
            out.write('f '+' '.join(str(i+1) for i in f)+'\n')
    print(f'{len(faces)} structured socket quads, open mouth; wall samples {chosen[0][1]:.5f}–{rim_z:.5f} mm')


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('source',type=Path)
    p.add_argument('profile',type=Path)
    p.add_argument('output',type=Path)
    a=p.parse_args()
    build(a.source,a.profile,a.output)
