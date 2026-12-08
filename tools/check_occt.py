#!/usr/bin/env python3
"""Import and cut a STEP solid with OCCT through optional cadquery-ocp."""
import json
import math
import sys
from pathlib import Path


def check(path):
    try:
        from OCP.Bnd import Bnd_Box
        from OCP.BRepAlgoAPI import BRepAlgoAPI_Cut
        from OCP.BRepBndLib import BRepBndLib
        from OCP.BRepCheck import BRepCheck_Analyzer
        from OCP.BRepGProp import BRepGProp
        from OCP.BRepPrimAPI import BRepPrimAPI_MakeBox
        from OCP.GProp import GProp_GProps
        from OCP.IFSelect import IFSelect_RetDone
        from OCP.STEPControl import STEPControl_Reader
        from OCP.TopAbs import TopAbs_SOLID
        from OCP.TopExp import TopExp_Explorer
        from OCP.gp import gp_Pnt
    except ImportError as error:
        return {"status": "SKIP", "stage": "dependency", "detail": str(error)}

    def checked_volume(shape):
        if (shape.IsNull() or not TopExp_Explorer(shape, TopAbs_SOLID).More()
                or not BRepCheck_Analyzer(shape).IsValid()):
            raise ValueError("OCCT shape is not a valid solid")
        properties = GProp_GProps()
        BRepGProp.VolumeProperties_s(shape, properties)
        volume = properties.Mass()
        if not math.isfinite(volume) or volume <= 0:
            raise ValueError("OCCT solid has nonpositive or nonfinite signed volume")
        return volume

    stage = "import"
    try:
        reader = STEPControl_Reader()
        if reader.ReadFile(str(path)) != IFSelect_RetDone or not reader.TransferRoots():
            raise ValueError("STEP read or transfer failed")
        solid = reader.OneShape()
        solids = TopExp_Explorer(solid, TopAbs_SOLID)
        if not solids.More():
            raise ValueError("OCCT found no solid")
        solids.Next()
        if solids.More():
            raise ValueError("OCCT found more than one solid")
        before = checked_volume(solid)
        stage = "cut"
        bounds = Bnd_Box()
        BRepBndLib.AddOptimal_s(solid, bounds)
        low, high = bounds.CornerMin().Coord(), bounds.CornerMax().Coord()
        spans = [b-a for a, b in zip(low, high)]
        axis = max(range(3), key=spans.__getitem__)
        longest = spans[axis]
        if not math.isfinite(longest) or longest <= 0:
            raise ValueError("Invalid solid bounds")
        padding = longest * .1
        start = [value-padding for value in low]
        size = [span+2*padding for span in spans]
        size[axis] = padding + .15*longest
        cutter = BRepPrimAPI_MakeBox(gp_Pnt(*start), *size).Shape()
        cut = BRepAlgoAPI_Cut(solid, cutter)
        if not cut.IsDone():
            raise ValueError("OCCT Boolean cut did not complete")
        after = checked_volume(cut.Shape())
        if before - after <= before*1e-8:
            raise ValueError("Cut did not measurably remove material")
        return {"status": "PASS", "stage": stage, "input_volume_mm3": before,
                "result_volume_mm3": after}
    except Exception as error:
        return {"status": "FAIL", "stage": stage, "detail": str(error)}


if __name__ == "__main__":
    result = check(Path(sys.argv[1]))
    Path(sys.argv[2]).write_text(json.dumps(result, indent=2) + "\n")
