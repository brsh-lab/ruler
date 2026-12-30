"""Surface-local brush regression. Run with the CAD environment's Python."""
from pathlib import Path
import math
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import cad_workspace as cad


def test_surface_brush():
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        bone = cad.BRepPrimAPI_MakeCylinder(12., 24.).Shape()
        path = folder / "reference.step"
        cad.write_step(bone, path)

        def stroke(degrees, erase=False, radius=2.5):
            normals = [[math.cos(math.radians(t)), math.sin(math.radians(t)), 0.] for t in degrees]
            return dict(radius=radius, erase=erase, normals=normals,
                        points=[[12*x, 12*y, 12.] for x, y, _ in normals])

        def preview(name, strokes, thickness=2, adaptive=False, rounded=True):
            out = folder / name
            out.mkdir()
            result = cad.run(dict(action="paintSolid", brush=strokes, values=[1,0,0,thickness,12,12],
                                  name=name, roundUpper=rounded, previewOnly=True, autoRim=adaptive, rimLimit=thickness*.76 if adaptive else .6,
                                  inputs=[dict(name="reference",path=path)]), out)
            assert len(result["bodies"]) == 1
            shape = cad.read_step(out / "0.step")
            assert len(cad.validated(shape)) == 1
            overlap = cad.BRepAlgoAPI_Common(shape, bone)
            assert overlap.IsDone() and abs(cad.volume(overlap.Shape())) < 1e-6
            return result

        strokes = [stroke(range(0, 51, 5)), stroke(range(55, 111, 5))]
        pad = preview("wrap", strokes)
        assert pad["contactArea"] > 80 and min(pad["rimRadii"]) > 0
        assert pad["bodies"][0]["bounds"][0] < -3
        assert pad["bodies"][0]["bounds"][3] > 13
        erased = preview("erase", strokes + [stroke([0], True, 1.)])
        assert 0 < erased["contactArea"] < pad["contactArea"]
        thick = preview("thick-wrap",strokes,7,True)
        # Compare against the same 7 mm blank. Thickness affects tangent
        # grouping and how far the blank reaches into the curved surface.
        unrounded = preview("thick-unrounded",strokes,7,True,False)
        assert abs(thick["contactArea"]-unrounded["contactArea"]) < .01, (thick,unrounded)
        assert thick["contactArea"] >= pad["contactArea"] - .01
        assert min(thick["rimRadii"]) > 0
        trimmed = preview("thick-erase",strokes+[stroke([0], True, 1.)],7,True)
        assert 0 < trimmed["contactArea"] < thick["contactArea"]
        floating = stroke([0])
        floating["points"][0][0] += 10
        try:
            preview("floating", [floating])
        except cad.CADError as error:
            assert str(error) == "paint_contact"
        else:
            raise AssertionError("Detached geometry cannot be accepted as contact")


if __name__ == "__main__":
    test_surface_brush()
    print("PASS: curved contact across views, eraser, STEP round-trip and detached body rejection")
