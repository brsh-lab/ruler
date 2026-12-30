"""Synthetic thick contact, adaptive sleeve and physically raised guide ID."""
from pathlib import Path
import math
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
import cad_workspace as c


def test_guide(folder):
    bone = c.BRepPrimAPI_MakeBox(c.gp_Pnt(-24,-20,-12),48,40,12).Shape()
    src = folder/'bone.step'
    c.write_step(bone, src)
    ref = dict(name='L1', path=str(src))

    def preview(tag, action, inputs, **params):
        out = folder/tag
        out.mkdir()
        data = c.run(dict(action=action, inputs=inputs, name='Guide', previewOnly=True, **params),out)
        model = c.read_step(out/'0.step')
        assert len(c.validated(model)) == 1
        check = c.BRepAlgoAPI_Common(model,bone)
        assert check.IsDone() and abs(c.volume(check.Shape())) < 1e-6
        return model, data, dict(name='Guide',path=str(out/'0.step'))

    pts = [[-18,-13,0],[18,-13,0],[18,13,0],[-18,13,0]]
    pad,data,target = preview('pad','surfacePatch',[ref],segments=list(zip(pts,pts[1:]+pts[:1])),
        values=[0,0,1,7,0,0],roundUpper=True,autoRim=True,rimLimit=5.32,
        surfacePoints=[[point, [0,0,1]] for point in pts])
    assert abs(data['contactArea'] - 36*26) < .01, data
    assert data['rimRadii'][0] > 4
    try:
        preview('wrong-side','surfacePatch',[ref],segments=list(zip(pts,pts[1:]+pts[:1])),
            values=[0,0,1,7,0,0],roundUpper=True,autoRim=True,rimLimit=5.32,
            surfacePoints=[[[0,0,-12],[0,0,-1]]])
    except c.CADError as e:
        assert str(e) == 'outline_contact'
    else:
        raise AssertionError('opposite face accepted')
    print('pad',data['contactArea'],data['rimRadii'],flush=True)
    values = [8.,3.,12.,.5,0,0,0,0,0,0,-12,3]
    sleeve,info,part = preview('sleeve','guideSleeve',[target],values=values,
                               autoJunction=True,anatomyPath=str(src))
    assert info['junctionRadius'] > .5 and info['guideDimensions'][:3] == [7,5,3], info
    marked,_,_ = preview('mark','emboss',[ref,part])
    assert c.volume(marked)>c.volume(sleeve)
    channel = c.BRepPrimAPI_MakeCylinder(1.499,13.).Shape()
    assert abs(c.volume(c.BRepAlgoAPI_Common(channel,marked).Shape())) < 1e-6
    print('sleeve', info['junctionRadius'], 'mark',c.volume(marked)-c.volume(sleeve),flush=True)
    real = c.round_junction
    def limit(*args):
        if args[-1] > .73:
            raise c.CADError("guide_fillet")
        return real(*args)
    with patch.object(c,'round_junction',side_effect=limit):
        radii = []
        c.guide_sleeve([pad],values,radii,True)
        assert .69 <= radii[0] <= .73, radii
    with patch.object(c,'round_junction',side_effect=c.CADError('guide_fillet')):
        radii = []
        model,_ = c.guide_sleeve([pad],values,radii,True)
        assert radii == [0] and len(c.validated(model)) == 1
    for name in ['T12','L4','C7','S1','T8','T10','C6','L2','L3','L5']:
        mesh,_,_ = preview('mark-'+name,'emboss',[dict(ref,name=name),target])
        assert c.volume(mesh) > c.volume(pad)
    small = c.BRepPrimAPI_MakeBox(c.gp_Pnt(0,0,0),2,2,2).Shape()
    try:
        c.emboss_guide(bone,small,'L1')
    except c.CADError as e:
        assert str(e) == 'mark_space'
    else:
        raise AssertionError('unsupported label accepted')
    print('PASS: contact footprint, full height, clear bore, marking, reduced and zero fillet',flush=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as d:
        test_guide(Path(d))
