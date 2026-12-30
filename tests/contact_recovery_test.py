"""Regression for tessellation mismatch and boundary contact near ridges."""
from pathlib import Path
import math
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import cad_workspace as c


def test_recovery(folder):
    bone = c.BRepPrimAPI_MakeBox(c.gp_Pnt(-10,-10,-10),20,20,10).Shape()
    src = folder / 'bone.step'
    c.write_step(bone, src)
    def run(tag, points, normals, radius, thickness):
        out = folder / tag
        out.mkdir()
        result = c.run(dict(action='paintSolid', inputs=[dict(name='bone',path=src)],
            values=[0,0,1,thickness,0,0], brush=[dict(points=points,normals=normals,radius=radius,erase=False)],
            name='guide', previewOnly=True, roundUpper=False, autoRim=True),out)
        assert len(result['bodies']) == 1
        guide = c.read_step(out/'0.step')
        assert len(c.validated(guide)) == 1
        overlap = c.BRepAlgoAPI_Common(guide,bone)
        assert overlap.IsDone() and abs(c.volume(overlap.Shape())) < 1e-6
        return guide,result
    # The display triangle can be below the true surface by more than
    # the requested thickness. Recover the exact surface before extrusion.
    guide,data = run('thin',[[0,0,-.08]],[[0,0,1]],2,.05)
    assert abs(c.bounds(guide)[5] - .05) < 1e-5
    assert abs(data['contactArea'] - math.pi*4) < 1e-4
    # Both sides of a sharp ridge: no second manual selection necessary.
    guide,data = run('edge',[[8,0,0],[9.8,0,0],[10,0,-.2],[10,0,-2]],
        [[0,0,1],[0,0,1],[1,0,0],[1,0,0]],2,3)
    assert data['contactArea'] > 12
    # A hit just outside the imprint boundary is within display tolerance.
    contact = c.BRepBuilderAPI_MakeFace(c.gp_Pln(c.gp_Pnt(0,0,0),c.gp_Dir(0,0,1)), -1,1,-1,1).Face()
    c.check_outline_hits([contact], [[[1.08,0,0],[0,0,1]]], [0,0,1])
    try:
        c.check_outline_hits([contact], [[[1.5,0,0],[0,0,1]]], [0,0,1])
    except c.CADError as e:
        assert str(e) == 'outline_contact'
    else:
        raise AssertionError('missing selected region accepted')
    print('PASS: thin contact recovery, ridge wrap, footprint boundary tolerance')

if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as folder:
        test_recovery(Path(folder))
