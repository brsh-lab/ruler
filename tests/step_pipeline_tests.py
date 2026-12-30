import json
import os
import re
import struct
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from assemble_step import assemble, step_name
from check_step import check, check_grouped, closed_shell_edges, read_entities
from check_remesh import obj, stl
from internal_sheet import split_attached_sheet
from convert import (ConversionError, fit_nurbs, fitted_with_planar_fallback,
                     fitted, main as convert_main, orient_stl, prepare_dense_planar_fallback,
                     smooth_with_refinement, verify_cad)
from verify_global import topology
from stl_seams import repair_microfacets, retriangulate_collinear_facets, solid_defects
from verify_global import signed_volume


class StepPipelineTests(unittest.TestCase):
    def setUp(self):
        workspace = TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.out = Path(workspace.name)
        self.fixture = ROOT / 'build/nurbs-test.step'

    def step(self, contents):
        path = self.out / 'modified.step'
        path.write_text(contents)
        return path

    def test_closed_body(self):
        self.assertEqual(check(self.fixture)['boundary_edges'], 0)

    def test_deviation_samples_are_distances_to_original_stl_in_mm(self):
        source = self.out / 'plane.stl'
        source.write_bytes(bytes(80) + struct.pack('<I12fH', 1, 0, 0, 1,
                                                   0, 0, 0, 2, 0, 0, 0, 2, 0, 0))
        preview = self.out / 'preview.obj'
        preview.write_text('v 0.5 0.5 0\nv 0.5 0.5 -0.125\nv 0.5 0.5 0.3\nf 1 2 3\n')
        distances = self.out / 'distances.f32'
        subprocess.run([ROOT / 'build/ou-deviation', source, preview, distances], check=True)
        values = struct.unpack('<3f', distances.read_bytes())
        for actual, expected in zip(values, (0, .125, .3)):
            self.assertAlmostEqual(actual, expected, places=6)

    def test_quadflow_distance_fallback_rebuilds_from_source(self):
        source = self.out / 'bone.stl'
        source.write_bytes(bytes(80) + struct.pack('<I', 12))
        failure = subprocess.CalledProcessError(3, [ROOT / 'build/ou-nurbs-verify'])
        manifest = {}
        with patch('convert.fitted', side_effect=failure), patch('convert.planar') as planar:
            with self.assertRaises(ConversionError) as strict:
                fitted_with_planar_fallback(source, self.out, .25, manifest, False)
            self.assertEqual(strict.exception.code, 'nurbs_tolerance')
            planar.assert_not_called()
            fitted_with_planar_fallback(source, self.out, .25, manifest, True)
            planar.assert_called_once_with(source, self.out, .25, manifest)
        self.assertEqual(manifest, {'requested_mode': 'fitted', 'fallback_reason': 'nurbs_tolerance'})

    def test_projected_refinement_preserves_closed_quad_topology_and_source(self):
        vertices, quads = obj(ROOT / 'examples/cube.obj')
        source = self.out / 'cube.stl'
        triangles = [(vertices[a], vertices[b], vertices[c]) for a, b, c, d in quads]
        triangles += [(vertices[a], vertices[c], vertices[d]) for a, b, c, d in quads]
        with source.open('wb') as stream:
            stream.write(bytes(80) + struct.pack('<I', len(triangles)))
            for face in triangles:
                stream.write(struct.pack('<12fH', 0, 0, 0, *(x for p in face for x in p), 0))
        original = source.read_bytes()
        output = self.out / 'refined.obj'
        subprocess.run([ROOT / 'build/ou-nurbs-fit', source, ROOT / 'examples/cube.obj',
                        output, '.25', '--refine-cage'], check=True)
        refined_vertices, faces = obj(output)
        self.assertEqual(len(faces), 4 * len(quads))
        self.assertTrue(all(len(face) == 4 for face in faces))
        result = topology(refined_vertices, faces)
        self.assertTrue(result['closed_oriented_edges'])
        self.assertEqual((result['euler'], result['components']), (2, 1))
        distances = self.out / 'refined.f32'
        subprocess.run([ROOT / 'build/ou-deviation', source, output, distances], check=True)
        self.assertLess(max(struct.unpack(f'<{len(refined_vertices)}f', distances.read_bytes())), 1e-6)
        self.assertEqual(source.read_bytes(), original)

    def test_segmentation_layout_is_optional_and_never_used_as_fit_reference(self):
        import hashlib
        source = self.out / 'reference.stl'
        source.write_bytes(bytes(80) + struct.pack('<I', 12))
        seed = self.out / (hashlib.sha256(source.read_bytes()).hexdigest() + '.stl')
        seed.write_bytes(b'failed layout')
        cage = ROOT / 'examples/cube.obj'
        seen = []

        def run(*command):
            i = command.index('--')
            seen.append(command[i+1])
            command[i+2].write_text(cage.read_text())

        def fit(reference, candidate, manifest, *args):
            self.assertEqual(reference, source)
            if candidate.name == 'segmentation-seed':
                raise ConversionError('quad_topology', 'reject seed')
            (candidate / 'surface.step').write_text('accepted original')

        with patch('convert.run', side_effect=run), patch('convert.fit_nurbs', side_effect=fit), \
             patch('convert.stl_topology', return_value=topology(*obj(cage))), patch('convert.verify_cad') as cad:
            manifest = {}
            fitted(source, self.out, .25, manifest, seed_directory=self.out)
            self.assertEqual(seen, [seed, source])
            self.assertFalse(manifest['segmentation_seed_used'])
            cad.assert_called_once()

    def test_failed_coarse_fits_require_full_gates_after_quad_refinement(self):
        source = self.out / 'source.stl'
        source.write_bytes(bytes(80) + struct.pack('<I', 12))
        cage = (ROOT / 'examples/cube.obj').read_text()
        checked = []

        def run(*command):
            if '--refine-cage' in command:
                command[3].write_text(cage)
            else:
                command[command.index('--') + 2].write_text(cage)

        def fit(source, candidate, manifest, *args):
            checked.append(candidate.name)
            if candidate.name in ('quadri-6000', 'quadri-14000'):
                raise subprocess.CalledProcessError(3, [ROOT / 'build/ou-nurbs-fit'])
            (candidate / 'fitted_control.obj').write_text(cage)
            if candidate.name != 'quadri-refine-2':
                (candidate / 'surface_continuous_bounds.json').write_text('{}')
                raise subprocess.CalledProcessError(3, [ROOT / 'build/ou-nurbs-verify'])
            manifest.update(status='experimental_geometry_checks_passed')
            (candidate / 'surface.step').write_text('accepted only after complete gates')

        manifest = {}
        with patch('convert.run', side_effect=run), patch('convert.fit_nurbs', side_effect=fit), \
             patch('convert.stl_topology', return_value=topology(*obj(ROOT / 'examples/cube.obj'))), \
             patch('convert.verify_cad') as cad, patch('convert.planar') as planar:
            fitted(source, self.out, .25, manifest)
        self.assertEqual(checked, ['quadri-6000', 'quadri-9000', 'quadri-14000',
                                   'quadri-refine-1', 'quadri-refine-2'])
        self.assertEqual(manifest['quad_refinement_levels'], 2)
        self.assertEqual(manifest['quad_backend'], 'QuadriFlow')
        self.assertEqual([attempt['status'] for attempt in manifest['quad_attempts']],
                         ['rejected'] * 4 + ['passed'])
        self.assertTrue((self.out / 'surface.step').is_file())
        cad.assert_called_once()
        planar.assert_not_called()

    def test_occt_uses_app_runtime_and_respects_explicit_override(self):
        runtime = self.out / 'cad-python'
        runtime.touch()
        runtime.chmod(0o700)
        (self.out / 'cad-python-path').write_text(str(runtime))
        calls = []

        def run(*command):
            calls.append(command[0])
            command[-1].write_text(json.dumps({'status': 'PASS'}))

        with patch('convert.ROOT', self.out), patch('convert.run', side_effect=run), \
             patch.dict(os.environ, {}, clear=True):
            manifest = {}
            verify_cad(self.out, manifest)
            self.assertTrue(manifest['cad_import_verified'])
            with patch.dict(os.environ, {'QUADLOOM_OCCT_PYTHON': '/explicit/python'}):
                verify_cad(self.out, {})
        self.assertEqual(calls, [str(runtime), '/explicit/python'])

    def test_dense_regularity_fallback_respects_remaining_distance_budget(self):
        source = self.out / 'dense.stl'
        source.write_bytes(bytes(80) + struct.pack('<I', 30001))
        simplified = self.out / 'faceted_input.stl'
        report = self.out / 'surface_step_check.json'
        regularity_failure = subprocess.CalledProcessError(3, [ROOT / 'build/ou-nurbs-fit'])
        manifest = {}
        with patch('convert.fitted', side_effect=regularity_failure), \
             patch('convert.prepare_dense_planar_fallback', return_value=(simplified, .0001)) as prepare, \
             patch('convert.planar') as planar:
            report.write_text(json.dumps({'max_plane_offset_mm': .00002}))
            fitted_with_planar_fallback(source, self.out, .25, manifest, True)
            prepare.assert_called_once_with(source, self.out, .25, manifest)
            planar.assert_called_once_with(simplified, self.out, .0001, manifest)
            self.assertEqual(manifest['fallback_reason'], 'nurbs_regularity')

            report.write_text(json.dumps({'max_plane_offset_mm': .00011}))
            with self.assertRaises(ConversionError) as failure:
                fitted_with_planar_fallback(source, self.out, .25, manifest, True)
            self.assertEqual(failure.exception.code, 'repair_tolerance')

    def test_dense_fallback_retries_distance_and_intersection_failures(self):
        source = self.out / 'dense.stl'
        source.write_bytes(bytes(80) + struct.pack('<I', 150000))
        topology = {'closed_oriented_edges': True, 'components': 1, 'euler': 2}
        manifest = {}

        def run(*command):
            tool = Path(command[0]).name
            if '--simplify-only' in command:
                target = command[-1]
                command[-2].write_bytes(bytes(80) + struct.pack('<I', target))
                return
            report = command[-1]
            report.write_text('{}')
            attempt = report.parent.name
            if (tool, attempt) in (('ou-bounds', 'faceted-27000'), ('ou-check', 'faceted-54000')):
                raise subprocess.CalledProcessError(3, command)

        with patch('convert.run', side_effect=run), patch('convert.stl_topology', return_value=topology):
            accepted, plane_budget = prepare_dense_planar_fallback(source, self.out, .25, manifest)
        self.assertEqual(accepted, self.out / 'faceted_input.stl')
        self.assertEqual(plane_budget, .0001)
        self.assertEqual(manifest['faceted_simplification_limit_mm'], .2499)
        self.assertEqual(manifest['faceted_input_triangles'], 81000)
        self.assertEqual([attempt['status'] for attempt in manifest['faceted_attempts']],
                         ['distance', 'intersections', 'passed'])
        self.assertTrue((self.out / 'faceted_input_bounds.json').is_file())
        self.assertTrue((self.out / 'faceted_input_intersections.json').is_file())

    def test_export_multiple_parts_preserves_names_and_separate_solids(self):
        second = self.fixture.with_suffix('.packed.step')
        output = self.out / 'assembly.step'
        names = ["Bone #12's", 'Позвонок L4']
        assemble([{'path': source, 'name': name} for source, name in zip([self.fixture, second], names)], output)
        _, entities = read_entities(output)
        products = [fields[1] for kind, fields in entities.values() if kind == 'PRODUCT']
        self.assertEqual(products, [step_name(name) for name in names])
        self.assertEqual(sum(kind == 'SHAPE_DEFINITION_REPRESENTATION' for kind, _ in entities.values()), 2)
        metrics = closed_shell_edges(output)
        self.assertEqual(metrics['closed_shells'], 2)
        self.assertEqual(sum(value for key, value in metrics.items() if key != 'closed_shells'), 0)

    def test_regular_packed_torus_compacts_cubic_knots(self):
        path = self.fixture.with_suffix('.per-quad-packed.step')
        packed = check_grouped(path)
        self.assertLessEqual(packed['spline_control_points'], 196)
        self.assertLess(packed['max_boundary_control_gap_mm'], 1e-9)

    def test_surface_model_cannot_pass_as_solid(self):
        data = re.sub(r"MANIFOLD_SOLID_BREP\(([^\n]+),(#\d+)\)",
                      r"SHELL_BASED_SURFACE_MODEL(\1,(\2))", self.fixture.read_text())
        data = data.replace('ADVANCED_BREP_SHAPE_REPRESENTATION',
                            'MANIFOLD_SURFACE_SHAPE_REPRESENTATION')
        path = self.step(data)
        with self.assertRaisesRegex(ValueError, 'MANIFOLD_SOLID_BREP'):
            check(path)

        data = data.replace('CLOSED_SHELL', 'OPEN_SHELL')
        faces = re.findall(r'^#(\d+)=ADVANCED_FACE.*$', data, re.M)
        data = re.sub(r"OPEN_SHELL\('',\([^\n]*\)\)", f"OPEN_SHELL('',(#{faces[0]}))", data)
        data = re.sub(r'^#(\d+)=ADVANCED_FACE[^\n]*\n',
                      lambda m: m[0] if m[1] == faces[0] else '', data, flags=re.M)
        self.assertEqual(check(self.step(data), allow_open=True)['boundary_edges'], 4)

    def test_shell_cannot_omit_a_face(self):
        data = re.sub(r"(CLOSED_SHELL\('',\(#\d+),#\d+", r"\1", self.fixture.read_text())
        with self.assertRaisesRegex(ValueError, 'every exported face'):
            check(self.step(data))

    def test_inward_stl_is_reoriented_without_moving_points(self):
        vertices, quads = obj(ROOT / 'examples/cube.obj')
        source = self.out / 'inward.stl'
        triangles = [(a, c, b) for a, b, c, d in quads] + [(a, d, c) for a, b, c, d in quads]
        with source.open('wb') as stream:
            stream.write(bytes(80) + struct.pack('<I', len(triangles)))
            for face in triangles:
                stream.write(struct.pack('<12fH', 0, 0, 0, *(x for i in face for x in vertices[i]), 7))
        oriented = orient_stl(source, self.out)
        original = stl(source)
        corrected = stl(oriented)
        self.assertLess(signed_volume(original, original[0][0]), 0)
        self.assertGreater(signed_volume(corrected, corrected[0][0]), 0)
        self.assertEqual(corrected, [(a, c, b) for a, b, c in original])
        self.assertEqual(oriented.read_bytes()[132:134], source.read_bytes()[132:134])

    def test_tiny_back_to_back_faces_are_removed_from_closed_stl(self):
        source = self.out / 'dirty.stl'
        vertices, quads = obj(ROOT / 'examples/cube.obj')
        triangles = [(vertices[a], vertices[b], vertices[c]) for a, b, c, d in quads]
        triangles += [(vertices[a], vertices[c], vertices[d]) for a, b, c, d in quads]
        a, b, c = (0., 0., 0.), (.0001, 0., 0.), (0., .0001, 0.)
        triangles.extend([(a, b, c), (a, c, b), (a, a, b)])
        with source.open('wb') as stream:
            stream.write(bytes(80) + struct.pack('<I', len(triangles)))
            for face in triangles:
                stream.write(struct.pack('<12fH', 0, 0, 0, *(x for p in face for x in p), 0))
        repaired = self.out / 'repair.stl'
        report = repair_microfacets(source, repaired, .25)
        self.assertEqual(report['removed_facets'], 3)
        self.assertEqual(report['geometry_bound_mm'], 0)
        self.assertEqual(stl(repaired), triangles[:12])

    def test_collinear_facet_is_replaced_without_moving_points(self):
        a, b, c, d = (0., 0., 0.), (2., 0., 0.), (0., 2., 0.), (0., 0., 2.)
        mid = (1., 0., 0.)
        faces = [(a, c, b), (a, mid, d), (mid, b, d), (b, c, d), (c, a, d), (a, b, mid)]
        self.assertEqual(solid_defects(faces)['degenerate_triangles'], 1)
        repaired = self.out / 'retriangulated.stl'
        self.assertEqual(retriangulate_collinear_facets(faces, repaired), 1)
        result = stl(repaired)
        self.assertFalse(any(solid_defects(result).values()))
        self.assertEqual({p for f in faces for p in f}, {p for f in result for p in f})
        self.assertEqual(signed_volume(faces, a), signed_volume(result, a))

    def test_section_sheet_separates_from_one_closed_shell(self):
        def ring(z, size):
            return [(-size,-size,z), (size,-size,z), (size,size,z), (-size,size,z)]

        def band(a, b):
            faces = []
            for i in range(4):
                j = (i + 1) % 4
                faces.extend([(a[i],a[j],b[j]), (a[i],b[j],b[i])])
            return faces

        outer_low, outer_high = ring(0.,2.), ring(2.,2.)
        inner_low, middle, inner_high = ring(0.,1.), ring(1.,1.), ring(2.,1.)
        shell = (band(outer_low,outer_high) + band(outer_high,inner_high) +
                 band(inner_high,middle) + band(middle,inner_low) +
                 band(inner_low,outer_low))
        sheet = [(middle[0],middle[1],middle[2]), (middle[0],middle[2],middle[3])]
        exterior, candidate = split_attached_sheet(shell + sheet)
        self.assertEqual(exterior, shell)
        self.assertEqual(candidate, sheet)
        self.assertIsNone(split_attached_sheet(shell + sheet[:1]))

    def test_nonmanifold_input_reports_defects_before_remeshing(self):
        a, b, c, d = (0., 0., 0.), (2., 0., 0.), (0., 2., 0.), (0., 0., 2.)
        faces = [(a, c, b), (a, b, d), (b, c, d), (c, a, d), (a, b, (1., -2., 0.))]
        source_file = self.out / 'open-sheet.stl'
        with source_file.open('wb') as stream:
            stream.write(bytes(80) + struct.pack('<I', len(faces)))
            for face in faces:
                stream.write(struct.pack('<12fH', 0, 0, 0, *(x for p in face for x in p), 0))
        output = self.out / 'conversion'
        result = subprocess.run([sys.executable, str(ROOT / 'tools/convert.py'), str(source_file),
                                 str(output), '--mode', 'smooth'], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        report = json.loads((output / 'conversion.json').read_text())
        self.assertEqual(report['error_code'], 'stl_topology_defects')
        self.assertEqual(report['source_mesh_defects']['non_manifold_edges'], 1)
        self.assertEqual(report['source_mesh_defects']['boundary_edges'], 2)
        self.assertFalse((output / 'surface.step').exists())

    def test_fitted_controls_are_verified_and_exported_without_reinterpolation(self):
        calls = []
        cage = self.out / 'quad.obj'
        cage.write_text('cage')
        fitted = self.out / 'fitted_control.obj'

        def fake_run(program, *args):
            name = Path(program).name
            calls.append((name, args))
            if name == 'ou-nurbs-fit':
                fitted.write_text('fitted')
            if name == 'ou-nurbs':
                (self.out / 'surface.step').write_text('step')
                (self.out / 'surface_patches.json').write_text('{}')

        manifest = {}
        with patch('convert.run', side_effect=fake_run), patch('convert.check_positive_surface'):
            fit_nurbs(self.out / 'input.stl', self.out, manifest, .25, 1, ['--coons-clamp'], True)
        self.assertEqual(calls[0][0], 'ou-nurbs-fit')
        self.assertEqual(calls[1][0], 'ou-nurbs')
        self.assertEqual((calls[1][1][0], calls[1][1][3]), (fitted, 0))
        self.assertEqual(calls[2][0], 'ou-nurbs-verify')
        self.assertEqual((calls[2][1][1], calls[2][1][3]), (fitted, 0))
        self.assertIn('fitted_control_sha256', manifest)

    def test_forward_only_tolerance_failure_retries_fit_using_stl_edges(self):
        (self.out / 'quad.obj').write_text('cage')
        fitted = self.out / 'fitted_control.obj'
        checks = []

        def fake_run(program, *args):
            name = Path(program).name
            if name == 'ou-nurbs-fit':
                if args[-1] == '--refine-edges':
                    self.assertEqual(args[1].read_text(), 'first')
                    fitted.write_text('refined')
                else:
                    fitted.write_text('first')
            elif name == 'ou-nurbs':
                (self.out / 'surface.step').write_text(fitted.read_text())
                (self.out / 'surface_patches.json').write_text('{}')
            elif name == 'ou-nurbs-verify':
                checks.append(args[1].read_text())
                report = {'source_to_nurbs': {'passed': len(checks) > 1},
                          'nurbs_to_source': {'passed': True}}
                args[5].write_text(json.dumps(report))
                if len(checks) == 1:
                    raise subprocess.CalledProcessError(3, [program])

        manifest = {}
        with patch('convert.run', side_effect=fake_run), patch('convert.check_positive_surface'):
            fit_nurbs(self.out / 'input.stl', self.out, manifest, .25, 1, ['--coons-clamp'], True)
        self.assertEqual(checks, ['first', 'refined'])
        self.assertEqual((self.out / 'first_fit/surface.step').read_text(), 'first')
        self.assertEqual((self.out / 'surface.step').read_text(), 'refined')
        self.assertTrue(manifest['refined_source_edges'])

    def test_tolerance_retry_refines_and_archives_only_failed_attempts(self):
        calls = []
        def simulate(source, destination, options, manifest, target_quads):
            calls.append(options.coarse_tolerance)
            (destination / 'surface.step').write_text(str(options.coarse_tolerance))
            if len(calls) < 3:
                raise subprocess.CalledProcessError(3, ['ou-nurbs-verify'])
        manifest = {}
        with patch('convert.smooth', side_effect=simulate):
            smooth_with_refinement(self.out / 'source.stl', self.out,
                                   SimpleNamespace(coarse_tolerance=None), manifest, 6000)
        self.assertEqual(calls, [None, .14, .10])
        self.assertEqual(manifest['coarse_tolerance_mm'], .10)
        self.assertEqual((self.out / 'rejected_fit_1' / 'surface.step').read_text(), 'None')
        self.assertEqual((self.out / 'rejected_fit_2' / 'surface.step').read_text(), '0.14')
        self.assertEqual((self.out / 'surface.step').read_text(), '0.1')

    def test_smooth_atlas_budget_switches_to_normalized_quad_backend(self):
        source = self.out / 'dense.stl'
        source.write_bytes(bytes(84))
        output = self.out / 'conversion'
        args = ['convert.py', str(source), str(output), '--mode', 'smooth']

        def accept(source, out, tolerance, manifest, normalize):
            self.assertTrue(normalize)
            self.assertEqual(tolerance, .25)
            manifest.update(mode='fitted', status='experimental_geometry_checks_passed')

        with patch.object(sys, 'argv', args), \
             patch('convert.orient_stl', return_value=source), \
             patch('convert.smooth_with_refinement',
                   side_effect=subprocess.CalledProcessError(4, ['ou-global'])), \
             patch('convert.fitted', side_effect=accept) as fitted, \
             patch('convert.verify_cad') as cad:
            convert_main()
        fitted.assert_called_once()
        cad.assert_not_called()
        manifest = json.loads((output / 'conversion.json').read_text())
        self.assertEqual(manifest['fallback_reason'], 'atlas_face_budget')
        self.assertEqual(manifest['mode'], 'fitted')

    def test_planar_limit_is_reported_before_remeshing(self):
        source = self.out / 'over-limit.stl'
        count = 30001
        source.write_bytes(bytes(80) + struct.pack('<I', count) + bytes(count * 50))
        output = self.out / 'conversion'
        result = subprocess.run([sys.executable, str(ROOT / 'tools/convert.py'), str(source),
                                 str(output), '--mode', 'planar'], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads((output / 'conversion.json').read_text())['error_code'],
                         'planar_triangle_limit')
        self.assertFalse((output / 'surface.step').exists())


if __name__ == '__main__':
    unittest.main()
