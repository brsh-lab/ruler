"""Round the non-contact rim and build a sleeve from markup without a screw file."""
import json
import math
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import uuid
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
import cad_workspace as cad


def test_link(folder, demo=None):
    def run(action, source, values, **kwargs):
        out = folder / str(len(list(folder.iterdir())))
        out.mkdir()
        request = dict(action=action, inputs=[dict(name='Base', path=source)], values=values,
                       name='Guide', roundUpper=True, **kwargs)
        response = cad.run(request, out)
        assert len(response['bodies']) == 1
        assert len(cad.validated(cad.read_step(out / '0.step'))) == 1
        return out, response

    source = folder / 'base.step'
    base = cad.BRepPrimAPI_MakeBox(cad.gp_Pnt(-18,-16,-15),36,32,15).Shape()
    cad.write_step(base, source)
    points = [[-12,-10,0],[12,-10,0],[12,10,0],[-12,10,0]]
    guide, data = run('surfacePatch', source, [0,0,1,2,0,0],
                      segments=list(zip(points,points[1:]+points[:1])))
    assert 900 < data['bodies'][0]['volume'] < 960
    plate = cad.read_step(guide / '0.step')
    # Below the rounding the entire contact footprint must remain intact.
    lower = cad.BRepPrimAPI_MakeBox(cad.gp_Pnt(-12,-10,0),24,20,1).Shape()
    assert abs(cad.volume(cad.BRepAlgoAPI_Common(plate,lower).Shape()) - 480) < 1e-5
    entry, tip = [0,0,0], [5,0,-18]
    _, combined = run('surfacePatch', source, [0,0,1,2,0,0], segments=[],
                      rawSegments=list(zip(points, points[1:] + points[:1])),
                      plannedSleeve=[8,0,10,.5,0] + entry + tip + [3])
    assert combined['usedRawOutline'] and combined['rimRadii'][0] > 0
    assert combined['guideDimensions'][2] == 3
    _, manual = run('surfacePatch', source, [0,0,1,2,0,0],
                    segments=list(zip(points, points[1:] + points[:1])),
                    plannedSleeve=[9,4,12,.7,0] + entry + tip + [3])
    contact, projection, bore, *_ = manual['guideDimensions']
    assert bore == 4 and abs(contact + projection - 12) < 1e-7
    for reverse in [0,1]:
        bore = 4 if reverse else 0
        out, result = run('guideSleeve', guide/'0.step', [8,bore,10,.5,reverse]+entry+tip+[3])
        thickness, projection, diameter, *axis = result['guideDimensions']
        assert abs(thickness-2*math.hypot(5,18)/18) < 1e-6
        assert diameter == (bore or 3) and abs(projection+thickness-10)<1e-7
        assert (axis[5] < axis[2]) == bool(reverse)
        assert abs((axis[3]-axis[0])*18 + (axis[5]-axis[2])*5) < 1e-6

    _, painted = run('paintSolid', source, [0,0,1,2,0,0],
                     brush=[dict(radius=2,erase=False,points=[[-3,0,0],[3,0,0]])])
    assert 60 < painted['bodies'][0]['volume'] < 2*(24+math.pi*4)
    _, arch = run('surfaceArch', source, [4,2],
                  surfacePoints=[[[x,0,0],[0,0,1]] for x in [-4,0,4]])
    assert 55 < arch['bodies'][0]['volume'] < 64

    curved = folder / 'curved.step'
    c = cad.BRepPrimAPI_MakeCylinder(cad.gp_Ax2(cad.gp_Pnt(0,0,-5),cad.gp_Dir(0,0,1)),2,10).Shape()
    cad.write_step(c,curved)
    x = math.sqrt(4-.36)
    p = [[x,-.6,-3],[x,.6,-3],[x,.6,3],[x,-.6,3]]
    run('surfacePatch',curved,[1,0,0,.45,x,x],segments=list(zip(p,p[1:]+p[:1])),modelTrim=[0,0,0,0,0,1])
    run('paintSolid',curved,[1,0,0,.4,2,2],brush=[dict(radius=.5,erase=False,points=[[2,0,-2],[2,0,2]])])
    samples=[[[2*math.cos(a),2*math.sin(a),1.1*math.sin(1.5*a)],[math.cos(a),math.sin(a),0]]
             for a in (0,.35,.7,1.05,1.4,1.75)]
    run('surfaceArch',curved,[1.2,.5],surfacePoints=samples)

    if demo:
        from OCP.StlAPI import StlAPI_Writer
        import shutil
        body = demo / 'bodies' / '0'
        body.mkdir(parents=True)
        for src, dst in [('0.step','result.step'), ('0.obj','surface.obj')]:
            shutil.copyfile(guide/src,body/dst)
        cad.BRepMesh_IncrementalMesh(plate,.05)
        writer = StlAPI_Writer()
        writer.ASCIIMode = False
        assert writer.Write(plate,str(body/'source.stl'))
        screw = dict(name='Винт 1',diameter=3,entry=dict(position=entry,body=0),tip=dict(position=tip,body=0))
        item = dict(id=str(uuid.uuid4()),hidden=False,geometry={'screw':{'_0':screw}})
        metadata = dict(name='Шаблон',sourceHidden=False,sourceDeleted=False,
                        output=dict(hidden=False,showingCage=False,externalSTEP=True))
        manifest = dict(version=1,bodies=[metadata],showEdges=False,selection=[],activeSide='step',mode='quadFlow',
                        frame=dict(center=[0,0,1],diameter=24),camera=dict(target=[0,0,0],yaw=.6,pitch=.4,distance=4),
                        measurements=dict(constructions=[item]))
        (demo / 'project.json').write_text(json.dumps(manifest))


if __name__ == '__main__':
    with TemporaryDirectory() as path:
        test_link(Path(path),Path(sys.argv[1]) if len(sys.argv)>1 else None)
    print('PASS: markup screw, manual bore, reverse, contact, rounded rim, plane trim, curved surfaces')
