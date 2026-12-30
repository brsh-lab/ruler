"""Feed a Swift patch request through OCCT at several thicknesses."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'tools'))
import cad_workspace as cad


def test_rim(folder, request):
    source = folder/'base.step'
    cad.write_step(cad.BRepPrimAPI_MakeBox(cad.gp_Pnt(-20,-20,-20),40,40,20).Shape(),source)
    request["inputs"][0]["path"] = str(source)
    def run(name, thickness):
        request["values"][3] = thickness
        out = folder/name
        out.mkdir()
        result = cad.run(request,out)
        shape = cad.read_step(out/'0.step')
        assert len(cad.validated(shape)) == 1
        assert abs(cad.bounds(shape)[5] - thickness) < 1e-4
        return result
    for thickness in (.1,.4,1,2,5,10):
        result = run(str(thickness), thickness)
        radius = result["rimRadii"][0]
        print('thickness',thickness,'radius',radius,flush=True)
        assert 0 < radius <= min(request["rimLimit"],thickness*.4)
    request["rimLimit"] = .15
    assert run('limited', 2)["rimRadii"] == [.15]
    with patch.object(cad,'BRepFilletAPI_MakeFillet',side_effect=RuntimeError('test')):
        failed = run('fallback', 2)
        assert failed["rimRadii"] == [0]
    request['roundUpper'] = False
    plain = run('plain', 2)
    assert 'rimRadii' not in plain
    assert plain['bodies'][0]['volume'] == failed['bodies'][0]['volume']
    print('PASS: six thicknesses, radius limit and explicit plain preview')


if __name__ == '__main__':
    with TemporaryDirectory() as path:
        test_rim(Path(path),json.loads(Path(sys.argv[1]).read_text()))
