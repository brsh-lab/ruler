#!/usr/bin/env python3
"""Run Quadloom regressions and report smooth and planar results separately."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import csv
import json
import subprocess
import sys
from pathlib import Path
from check_step import closed_shell_edges

CONVERTER = Path(__file__).with_name("convert.py")
OCCT_CHECK = Path(__file__).with_name("check_occt.py")


def report(path):
    return json.loads(path.read_text()) if path.is_file() else {}


def metrics(destination, timeout, planar_only):
    quad_dir = destination if (destination / "quad.json").exists() else destination / "rejected_smooth"
    quad = report(quad_dir / "quad.json")
    checks = report(quad_dir / "quad_check_acceptance.json").get("checks", {})
    quad_collisions = report(quad_dir / "quad_check_intersections.json")
    surface_collisions = {} if planar_only else report(destination / "surface_intersections.json")
    seam = {} if planar_only else report(destination / "surface_report.json")
    step = destination / "surface.step"
    initial = quad.get("recovery_quads_initial")
    cleared = quad.get("recovery_quads_cleared")
    gap = seam.get("max_sampled_seam_gap_mm")
    angle = seam.get("max_sampled_seam_normal_angle_degrees")
    topology = {}
    boolean = {"status": "SKIP", "stage": "no_step"}
    if step.is_file():
        try:
            topology = closed_shell_edges(step)
        except (KeyError, ValueError, IndexError, TypeError) as error:
            topology["topology_error"] = str(error)
        try:
            result = subprocess.run([sys.executable, str(OCCT_CHECK), str(step),
                                     str(destination / "occt.json")],
                                    capture_output=True, text=True, timeout=timeout)
            boolean = report(destination / "occt.json") if result.returncode == 0 else {
                "status": "FAIL", "stage": "process", "detail": result.stderr.strip()[-500:]
            }
        except subprocess.TimeoutExpired:
            boolean = {"status": "TIMEOUT", "stage": "occt", "detail": f"{timeout} s"}
    return {
        "closed_shells": topology.get("closed_shells"),
        "boundary_edges": topology.get("boundary_edges"),
        "non_manifold_edges": topology.get("non_manifold_edges"),
        "inconsistent_edge_orientation": topology.get("inconsistent_edge_orientation"),
        "topology_error": topology.get("topology_error"),
        "max_gap_mm": gap,
        "max_normal_angle_deg": angle,
        "sampled_gap_pass": None if gap is None else gap < 1e-4,
        "sampled_normal_angle_pass": None if angle is None else angle < .1,
        "recovery_quads_initial": initial,
        "recovery_quads_cleared": cleared,
        "recovery_quads_remaining": quad.get("recovery_quads_remaining"),
        "recovery_cleared_pct": 100 * cleared / initial if initial and cleared is not None else None,
        "recovery_moves_accepted": quad.get("repair_moves"),
        "recovery_trials_rejected": quad.get("recovery_trials_rejected"),
        "self_intersecting_pairs_initial": quad.get("initial_intersections"),
        "self_intersecting_pairs_remaining": quad.get("remaining_intersections"),
        "quad_intersection_examples": [[a//2, b//2] for a, b in quad_collisions.get("examples", [])],
        "surface_intersecting_pairs": surface_collisions.get("intersecting_pairs"),
        "surface_intersection_examples": surface_collisions.get("examples", []),
        "failed_quad_checks": [name for name, ok in checks.items() if not ok],
        "occt_boolean": boolean.get("status"),
        "occt_stage": boolean.get("stage"),
        "occt_detail": boolean.get("detail"),
        "occt_input_volume_mm3": boolean.get("input_volume_mm3"),
        "occt_result_volume_mm3": boolean.get("result_volume_mm3"),
    }


def write_summary(directory, rows):
    temp = directory / "summary.json.tmp"
    temp.write_text(json.dumps(rows, indent=2, ensure_ascii=False) + "\n")
    temp.replace(directory / "summary.json")
    temp = directory / "summary.csv.tmp"
    with temp.open("w", newline="", encoding="utf-8-sig") as output:
        writer = csv.DictWriter(output, fieldnames=list(rows[0]))
        writer.writeheader()
        for row in rows:
            writer.writerow({key: json.dumps(value, ensure_ascii=False)
                             if isinstance(value, list) else value for key, value in row.items()})
    temp.replace(directory / "summary.csv")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stl_directory", type=Path)
    parser.add_argument("output_directory", type=Path)
    parser.add_argument("--extra", type=Path, action="append", default=[])
    parser.add_argument("--local-projection", action="store_true")
    parser.add_argument("--jobs", type=int, choices=range(1, 9), default=1)
    parser.add_argument("--mode", choices=("auto", "smooth"), default="auto")
    parser.add_argument("--quads", type=int, default=12000)
    parser.add_argument("--sweeps", type=int, choices=range(1, 101), default=40)
    parser.add_argument("--occt-timeout", type=int, default=120)
    options = parser.parse_args()
    if options.occt_timeout <= 0:
        parser.error("--occt-timeout must be positive")
    directory = options.stl_directory.resolve(strict=True)
    files = sorted((p for p in directory.iterdir() if p.is_file() and p.suffix.lower() == ".stl"),
                   key=lambda p: (p.stat().st_size, p.name))
    files.extend(p.resolve(strict=True) for p in options.extra)
    files = list(dict.fromkeys(p.resolve(strict=True) for p in files))
    if not files:
        parser.error("No STL files found")
    options.output_directory.mkdir(parents=True, exist_ok=False)
    def convert_case(item):
        i, path = item
        destination = options.output_directory / f"{i:02}"
        log_path = destination.with_suffix(".log")
        args = ["--local-projection"] if options.local_projection else []
        with log_path.open("w") as log:
            result = subprocess.run(
                [sys.executable, str(CONVERTER), str(path), str(destination),
                 "--mode", options.mode, "--quads", str(options.quads),
                 "--sweeps", str(options.sweeps), *args],
                stdout=log, stderr=subprocess.STDOUT,
            )
        record = report(destination / "conversion.json")
        lines = log_path.read_text().splitlines()
        stages = [line.removeprefix("OU_STAGE ") for line in lines if line.startswith("OU_STAGE ")]
        errors = [line.strip() for line in lines if line.lstrip().startswith(("Error:", "FAIL:", "ValueError:"))]
        status = record.get("status", "failed")
        outcome = {
            "experimental_geometry_checks_passed": "smooth",
            "planar_checks_passed": "planar_only",
        }.get(status, "failed") if result.returncode == 0 else "failed"
        return i, {
            "model": path.name, "outcome": outcome, "log": log_path.name,
            "last_stage": stages[-1] if stages else None,
            "conversion_error": errors[-1] if errors else record.get("error"),
            "max_weld_displacement_mm": record.get("weld_max_displacement_mm"),
            **metrics(destination, options.occt_timeout, outcome == "planar_only"),
        }

    summary = {}
    with ThreadPoolExecutor(max_workers=options.jobs) as executor:
        cases = [executor.submit(convert_case, item) for item in enumerate(files)]
        for future in as_completed(cases):
            i, result = future.result()
            summary[i] = result
            print(f'{result["outcome"]:11} {result["model"]}', flush=True)
            rows = [summary[k] for k in sorted(summary)]
            write_summary(options.output_directory, rows)
    return 0 if all(case["outcome"] == "smooth" for case in summary.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
