"""Synthetic CAD regression and optional desktop demonstration fixture."""
from pathlib import Path
from tempfile import TemporaryDirectory
import math
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import cad_workspace as cad


def test_guides(folder):
    g = cad.BRepPrimAPI_MakeBox(cad.gp_Pnt(-12, -10, 0), 24, 20, 2).Shape()
    def screw(x, slope):
        return cad.BRepPrimAPI_MakeCylinder(cad.gp_Ax2(cad.gp_Pnt(x, 0, 3),
                                               cad.gp_Dir(slope, 0, -1)), 1.5, 22).Shape()
    def save(name, shape):
        path = folder / (name + ".step")
        cad.write_step(shape, path)
        return {"name": name, "path": str(path)}
    guide = save("Guide", g)
    cylinder = save("Cylinder", screw(0, .3))
    cad.write_step(cad.assembly([g, screw(0, .3)]), folder / "Guide-demo.step")
    for reverse in [0, 1]:
        out = folder / str(reverse)
        out.mkdir()
        data = cad.run(dict(action="guideSleeve", name="Joined", inputs=[guide, cylinder],
                            values=[8, 0, 8, .6, reverse]), out)
        t, h, bore, *axis = data["guideDimensions"]
        assert abs(t - 2*math.sqrt(1.09)) < 1e-6 and abs(t+h-8) < 1e-7
        assert abs(bore-3) < 1e-6 and (axis[5] < axis[2]) == bool(reverse)
        assert len(cad.validated(cad.read_step(out / "0.step"))) == 1
        assert (out / "0.obj").stat().st_size
    flat, _ = cad.guide_sleeve([g,screw(0,0)], [8,4,8,0,0])
    assert abs(cad.volume(flat) - (960 + math.pi*(16*6-4*8))) < 1e-5
    curved = cad.BRepPrimAPI_MakeCylinder(cad.gp_Ax2(cad.gp_Pnt(0,-10,-20),cad.gp_Dir(0,1,0)),22,20).Shape()
    core = cad.BRepPrimAPI_MakeCylinder(cad.gp_Ax2(cad.gp_Pnt(0,-11,-20),cad.gp_Dir(0,1,0)),20,22).Shape()
    half = cad.BRepPrimAPI_MakeBox(cad.gp_Pnt(-15,-11,-10),30,22,18).Shape()
    shell = cad.BRepAlgoAPI_Common(cad.subtract(curved,core), half).Shape()
    curved_guide, dims = cad.guide_sleeve([shell,screw(0,0)], [8,0,8,.5,0])
    assert abs(dims[0]-2) < 1e-5 and len(cad.validated(curved_guide)) == 1
    for shape, values, expected in [
        (g,[8,0,8,0,0],"guide_cylinder"),(screw(0,0),[8,0,2,0,0],"guide_height"),
        (screw(0,0),[8,9,8,0,0],"dimensions"),(screw(20,0),[8,0,8,0,0],"guide_crossing"),
        (screw(11,0),[8,0,8,0,0],"guide_footprint"),(screw(0,0),[8,0,8,90,0],"guide_fillet")]:
        try:
            cad.guide_sleeve([g,shape],values)
        except cad.CADError as e:
            assert str(e)==expected, e
        else:
            raise AssertionError(expected)


if __name__ == "__main__":
    with TemporaryDirectory() as path:
        test_guides(Path(path))
        if len(sys.argv)>1:
            Path(sys.argv[1]).write_bytes((Path(path)/"Guide-demo.step").read_bytes())
    print("Guide sleeve tests passed")
