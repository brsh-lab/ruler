#!/usr/bin/env python3
"""Own STL -> closed quad atlas -> bicubic NURBS -> experimental STEP, with gates."""
import argparse,subprocess,sys,json,hashlib
from pathlib import Path
from datetime import datetime,timezone
import os
import signal
import shutil
import struct
import math
import time
from planar_step import is_rectilinear, PLANAR_TRIANGLE_LIMIT, DENSE_PLANAR_TRIANGLE_LIMIT
from check_step import check_shell, closed_shell_edges, read_entities, shell_edge_metrics
from check_remesh import stl, obj
from verify_global import signed_volume, stl_topology, topology
from internal_sheet import split_attached_sheet, write_stl
from stl_seams import (close_numerical_seams, repair_microfacets, retriangulate_collinear_facets,
                       solid_defects)
ROOT=Path(__file__).resolve().parents[1]
def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()
current_process = None
cancelled = False

def blender_thread_limit():
 configured=os.environ.get('QUADLOOM_MAX_THREADS')
 if configured is None:
  return max(1,(os.cpu_count() or 1)//2)
 try:
  limit=int(configured)
 except ValueError:
  limit=0
 if limit<1:
  raise ValueError('QUADLOOM_MAX_THREADS must be a positive integer')
 return limit

def cancel_conversion(_signum, _frame):
 global cancelled
 cancelled = True
 if current_process is not None:
  terminate_group(current_process)

def terminate_group(process):
 try:
  os.killpg(process.pid, signal.SIGTERM)
 except ProcessLookupError:
  pass

def run(*cmd):
 global current_process
 if cancelled:
  raise InterruptedError('Conversion cancelled')
 with subprocess.Popen([str(x) for x in cmd], start_new_session=True) as process:
  current_process = process
  try:
   if cancelled:
    terminate_group(process)
   code = process.wait()
  finally:
   current_process = None
 if cancelled:
  raise InterruptedError('Conversion cancelled')
 if code:
  raise subprocess.CalledProcessError(code, cmd)

class ConversionError(ValueError):
 def __init__(self, code, detail):
  super().__init__(detail)
  self.code=code


def orient_stl(source, out):
 triangles=stl(source)
 if not triangles:
  raise ConversionError('stl_format','The binary STL has no triangles')
 volume=signed_volume(triangles,triangles[0][0])
 if not math.isfinite(volume) or volume==0:
  raise ConversionError('solid_orientation','STL has zero or nonfinite signed volume')
 if volume>0:
  return source

 # Reverse winding and stored normals, retaining coordinates and STL attributes.
 data=bytearray(source.read_bytes())
 for i in range(len(triangles)):
  start=84+50*i
  normal=struct.unpack_from('<3f',data,start)
  struct.pack_into('<3f',data,start,*(-value for value in normal))
  b,c=start+24,start+36
  data[b:b+12],data[c:c+12]=data[c:c+12],data[b:b+12]
 normalized=out/'oriented_input.stl'
 normalized.write_bytes(data)
 return normalized


def recover_internal_sheet(triangles, out, manifest, tolerance):
 blender=Path(os.environ.get('QUADLOOM_BLENDER','/Applications/Blender.app/Contents/MacOS/Blender'))
 if not blender.is_file() or not os.access(blender,os.X_OK):
  return None
 parts=split_attached_sheet(triangles)
 if parts is None:
  return None
 stage('repair_sheet')
 shell,sheet=parts
 recovery=out/'sheet_repair'
 recovery.mkdir()
 exterior=recovery/'exterior.stl'
 interior=recovery/'interior_candidate.stl'
 simplified=recovery/'exterior_simplified.stl'
 if solid_defects(shell)['degenerate_triangles']:
  if not retriangulate_collinear_facets(shell,exterior):
   return None
  shell=stl(exterior)
 else:
  write_stl(exterior,shell)
 write_stl(interior,sheet)
 contact=recovery/'split_geometry.stl'
 write_stl(contact,shell+sheet)
 try:
  run(ROOT/'build/ou-check',contact,recovery/'contacts.json')
  run(blender,'-b','--factory-startup','-t',blender_thread_limit(),'--python-exit-code',1,
      '-P',ROOT/'tools/check_internal_sheet.py','--',exterior,interior,simplified)
 except subprocess.CalledProcessError:
  return None
 candidate=simplified if simplified.is_file() else exterior
 if candidate!=exterior:
  actual=stl_topology(candidate)
  expected=stl_topology(exterior)
  if (not actual['closed_oriented_edges'] or
      any(actual[key]!=expected[key] for key in ('components','euler'))):
   raise ConversionError('repair_tolerance','Exterior simplification changed closed topology')
  # Reserve a small part of the tolerance for the planar STEP writer.
  plane_margin=min(.0001,tolerance*.1)
  try:
   run(ROOT/'build/ou-bounds',exterior,candidate,tolerance-plane_margin,
       recovery/'exterior_bounds.json')
  except subprocess.CalledProcessError as error:
   raise ConversionError('repair_tolerance','Exterior simplification did not meet the STL tolerance') from error
  manifest['repair_step_plane_margin_mm']=plane_margin
 manifest['internal_sheet_triangles_removed']=len(sheet)
 manifest['repair_distance_reference']='closed exterior shell'
 print(f'Removed {len(sheet)} confirmed internal sheet triangles. Exporting the exterior.',flush=True)
 return candidate


def prepare_solid_topology(source, out, manifest, recover_tolerance=None):
 triangles=stl(source)
 report=solid_defects(triangles)
 if not any(report.values()):
  return source
 manifest['source_mesh_defects']=report
 print('STL topology: '+json.dumps(report,ensure_ascii=False),flush=True)
 if report['degenerate_triangles']==sum(report.values()):
  repaired=out/'retriangulated_input.stl'
  count=retriangulate_collinear_facets(triangles,repaired)
  if count:
   manifest.update(retriangulated_facets=count,retriangulated_input_sha256=sha(repaired))
   print(f'Retriangulated {count} collinear facets with no vertex movement.',flush=True)
   return repaired
 if (recover_tolerance is not None and report['non_manifold_edges'] and
     not any(report[key] for key in ('boundary_edges','inconsistent_winding_edges','nonfinite_triangles'))):
  exterior=recover_internal_sheet(triangles,out,manifest,recover_tolerance)
  if exterior is not None:
   return exterior
 raise ConversionError('stl_topology_defects','STL cannot be verified as a closed, nondegenerate mesh')


def check_positive_surface(path):
 vertices,faces=obj(path)
 volume=signed_volume(((vertices[f[0]],vertices[f[j]],vertices[f[j+1]])
                       for f in faces for j in range(1,len(f)-1)),vertices[0]) if vertices else 0
 if not math.isfinite(volume) or volume<=0:
  raise ConversionError('solid_orientation','Reconstructed STEP has nonpositive signed volume')


def verify_cad(out, manifest):
 stage('cad_verify')
 report=out/'surface_occt.json'
 python=os.environ.get('QUADLOOM_OCCT_PYTHON')
 if not python:
  configured=ROOT/'cad-python-path'
  candidates=([Path(configured.read_text().strip())] if configured.is_file() else [])
  candidates.append(ROOT/'build/cad-runtime/bin/python3')
  python=next((str(path) for path in candidates if path.is_file() and os.access(path,os.X_OK)),
              sys.executable)
 run(python,ROOT/'tools/check_occt.py',out/'surface.step',report)
 result=json.loads(report.read_text())
 manifest['cad_check']=result
 manifest['cad_import_verified']=result['status']=='PASS'
 print(f"OCCT STEP check: {result['status']}",flush=True)
 if result['status']=='FAIL':
  raise ConversionError('cad_check_failed', result.get('detail','OCCT rejected STEP'))


def stage(name):
 print(f'OU_STAGE {name}', flush=True)

def verified_quad(source, out, a, manifest, target_quads, allow_surface_fit=False):
 manifest['flow_guided']=True
 stage('quad')
 options=['--local-projection'] if a.local_projection else []
 if a.coarse_tolerance is not None:
  options.append(f'--coarse-tolerance-mm={a.coarse_tolerance}')
 if a.scale_aware:
  options.extend(['--scale-aware',f'--fit-tolerance-mm={a.tolerance}'])
 run(ROOT/'build/ou-global',source,out/'quad',target_quads,2,a.sweeps,*options)
 tolerance=a.tolerance
 if a.scale_aware:
  quad_stats=json.loads((out/'quad.json').read_text())
  tolerance=min(tolerance,quad_stats['effective_fit_tolerance_mm'])
  manifest['scale_aware_tolerance_mm']=tolerance
  print(f'Size-aware verification tolerance: {tolerance:.8g} mm',flush=True)
 stage('quad_verify')
 try:
  run(sys.executable,ROOT/'tools/verify_global.py',source,out/'quad.obj',tolerance,out/'quad_check')
 except subprocess.CalledProcessError as failure:
  acceptance=out/'quad_check_acceptance.json'
  if not allow_surface_fit or failure.returncode!=3 or not acceptance.is_file():
   raise
  verdict=json.loads(acceptance.read_text())
  if verdict.get('hard_failures')!=['both_direction_tolerance_bound']:
   raise
  manifest.update(quad_distance_deferred=True, target_quads=target_quads,
                  quad_sha256=sha(out/'quad.obj'))
  stage('nurbs_candidate')
  return tolerance
 manifest.update(status='quad_checks_passed', target_quads=target_quads,
                 quad_sha256=sha(out/'quad.obj'))
 stage('quad_ready')
 return tolerance


def smooth(source, out, a, manifest, target_quads):
 manifest.pop('quad_distance_deferred',None)
 tolerance=verified_quad(source, out, a, manifest, target_quads, allow_surface_fit=True)
 fit_options=['--coons-clamp'] if manifest.get('quad_distance_deferred') else []
 manifest['target_quads']=target_quads
 fit_nurbs(source,out,manifest,tolerance,2,fit_options)


def fit_nurbs(source, out, manifest, tolerance, block_side, fit_options, fit_cage=False):
 fit_options=[*fit_options,'--preserve-regular']
 stage('nurbs')
 cage=out/'quad.obj'
 interpolate=1
 if fit_cage:
  cage=out/'fitted_control.obj'
  run(ROOT/'build/ou-nurbs-fit',source,out/'quad.obj',cage,tolerance)
  interpolate=0
 try:
  export_and_verify_nurbs(source,cage,out,tolerance,interpolate,block_side,fit_options)
 except subprocess.CalledProcessError as error:
  if (not fit_cage or Path(error.cmd[0]).name!='ou-nurbs-verify' or error.returncode!=3):
   raise
  certificate=json.loads((out/'surface_continuous_bounds.json').read_text())
  if certificate['source_to_nurbs']['passed'] or not certificate['nurbs_to_source']['passed']:
   raise
  first_fit=out/'first_fit'
  first_fit.mkdir()
  for artifact in out.glob('surface*'):
   artifact.rename(first_fit/artifact.name)
  original=cage.rename(first_fit/cage.name)
  stage('nurbs_edges')
  run(ROOT/'build/ou-nurbs-fit',source,original,cage,tolerance,'--refine-edges')
  manifest['refined_source_edges']=True
  export_and_verify_nurbs(source,cage,out,tolerance,interpolate,block_side,fit_options)
 if fit_cage:
  manifest['fitted_control_sha256']=sha(cage)
 run(ROOT/'build/ou-check',out/'surface.obj',out/'surface_intersections.json')
 run(sys.executable,ROOT/'tools/check_step.py',out/'surface.step',out/'surface_step_check.json','--grouped')
 check_positive_surface(out/'surface.obj')
 manifest.update(status='experimental_geometry_checks_passed', step_sha256=sha(out/'surface.step'),quad_sha256=sha(out/'quad.obj'),patches_sha256=sha(out/'surface_patches.json'),limitations=['G1 is measured at samples, not certified','Continuous self-intersection certification is not implemented','CAD import and Boolean result are recorded separately'])


def export_and_verify_nurbs(source, cage, out, tolerance, interpolate, block_side, options):
 run(ROOT/'build/ou-nurbs',cage,out/'surface',4,interpolate,40,block_side,*options,'--packed')
 stage('step_verify')
 run(ROOT/'build/ou-nurbs-verify',source,cage,tolerance,interpolate,40,
     out/'surface_continuous_bounds.json',*options)


def smooth_with_refinement(source, out, a, manifest, target_quads):
 from copy import copy

 trials=(a.coarse_tolerance,) if a.coarse_tolerance is not None else (None,.14,.10)
 for index, coarse in enumerate(trials):
  options=copy(a)
  options.coarse_tolerance=coarse
  manifest['coarse_tolerance_mm']=.25 if coarse is None else coarse
  try:
   return smooth(source,out,options,manifest,target_quads)
  except subprocess.CalledProcessError as failure:
   if (index==len(trials)-1 or failure.returncode!=3 or
       Path(failure.cmd[0]).name!='ou-nurbs-verify'):
    raise
   retry=out/f'rejected_fit_{index+1}'
   retry.mkdir()
   for artifact in out.iterdir():
    if artifact.is_file() and artifact.name.startswith(('quad','surface')):
     artifact.rename(retry/artifact.name)
   print(f'Retrying with finer quad reconstruction ({trials[index+1]} mm coarse tolerance).',flush=True)


def stl_triangle_count(source):
 with source.open('rb') as stream:
  stream.seek(80)
  return struct.unpack('<I',stream.read(4))[0]


def fitted(source, out, tolerance, manifest, normalize=False, seed_directory=None):
 blender=Path(os.environ.get('QUADLOOM_BLENDER','/Applications/Blender.app/Contents/MacOS/Blender'))
 if not blender.is_file() or not os.access(blender,os.X_OK):
  raise ConversionError('blender_missing','Blender is required for QuadriFlow')
 normalize=normalize or stl_triangle_count(source)>=200000
 source_topology=stl_topology(source)
 if not source_topology['closed_oriented_edges']:
  raise ConversionError('source_topology','STL requires a closed shell with consistent winding')
 threads=blender_thread_limit()
 manifest['blender_threads']=threads
 manifest['source_topology']=source_topology
 attempts=manifest.setdefault('quad_attempts',[])
 refinable=[]

 def fit_candidate(candidate, density, refinement=0):
  trial={}
  attempt={'target_quads':density,'refinement_levels':refinement,
           'directory':candidate.name,'actual_quads':len(obj(candidate/'quad.obj')[1])}
  attempts.append(attempt)
  started=time.monotonic()
  try:
   mapped=topology(*obj(candidate/'quad.obj'))
   if (not mapped['closed_oriented_edges'] or
       any(mapped[key]!=source_topology[key] for key in ('euler','components'))):
    raise ConversionError('quad_topology','QuadriFlow changed the number of components or holes')
   stage('nurbs_candidate')
   fit_nurbs(source,candidate,trial,tolerance,1,['--coons-clamp'],True)
   verify_cad(candidate,trial)
  except (subprocess.CalledProcessError, ConversionError) as error:
   attempt.update(status='rejected',error=str(error))
   if isinstance(error,subprocess.CalledProcessError):
    attempt.update(tool=Path(error.cmd[0]).name,returncode=error.returncode)
    # A regular fitted cage that failed distance coverage is a useful starting
    # point. A failed Jacobian, topology or CAD check is never accepted here.
    if (attempt['tool']=='ou-nurbs-verify' and error.returncode==3 and
        (candidate/'fitted_control.obj').is_file()):
     refinable.append((candidate,density))
   else:
    attempt['error_code']=error.code
   bounds=candidate/'surface_continuous_bounds.json'
   if bounds.is_file():
    attempt['distance_check']=json.loads(bounds.read_text())
   raise
  else:
   attempt['status']='passed'
  finally:
   attempt['fit_seconds']=round(time.monotonic()-started,3)
  for artifact in candidate.iterdir():
   artifact.replace(out/artifact.name)
  candidate.rmdir()
  manifest.update(trial,mode='fitted',flow_guided=False,quad_backend='QuadriFlow',
                  target_quads=density,actual_quads=attempt['actual_quads'],
                  quad_refinement_levels=refinement,normalized_quad_coordinates=normalize)

 failure=None
 # Only the initial quad layout can use a segmentation proxy. Fit and
 # verify every candidate against the full reference, including retries.
 layouts=[(source,d) for d in (6000,9000,14000)]
 if seed_directory:
  seed=seed_directory/(sha(source)+'.stl')
  if seed.is_file():
   layouts.insert(0,(seed,6000))
 for layout,density in layouts:
  using_seed=layout!=source
  candidate=out/('segmentation-seed' if using_seed else f'quadri-{density}')
  candidate.mkdir()
  try:
   stage('quad')
   run(blender,'-b','--factory-startup','-t',threads,'--python-exit-code',1,
       '-P',ROOT/'tools/quadriflow_cage.py','--',layout,candidate/'quad.obj','--quads',density,
       *(['--normalize'] if normalize else []))
   fit_candidate(candidate,density)
   manifest['segmentation_seed_used']=using_seed
  except (subprocess.CalledProcessError, ConversionError) as error:
   failure=error
   manifest.setdefault('rejected_targets',[]).append(density)
   print(f'QuadriFlow target {density} rejected: {error}',flush=True)
   continue
  else:
   return

 # Retrying the same coarse field at a larger target can move its singularities
 # into narrow features. Refine the densest regular fit instead, retaining its
 # quad connectivity and adding source-projected control points. No input STL
 # is simplified, and no rejected surface is promoted to the result.
 if refinable:
  base,density=refinable[-1]
  for level in (1,2):
   if len(obj(base/'fitted_control.obj')[1])*4>200000:
    break
   candidate=out/f'quadri-refine-{level}'
   candidate.mkdir()
   stage('quad')
   run(ROOT/'build/ou-nurbs-fit',source,base/'fitted_control.obj',candidate/'quad.obj',
       tolerance,'--refine-cage')
   try:
    fit_candidate(candidate,density,level)
   except (subprocess.CalledProcessError, ConversionError) as error:
    failure=error
    print(f'Quad refinement {level} rejected: {error}',flush=True)
    if not refinable or refinable[-1][0]!=candidate:
     break
    base=candidate
   else:
    return
 if failure is not None:
  raise failure


def helical_profile(source, out, manifest):
 stage('profile')
 run(ROOT/'build/ou-profile', source, out/'profile.json', out/'band.obj', out/'surface.step')
 run(sys.executable, ROOT/'tools/check_step.py', out/'surface.step', out/'surface_step_check.json', '--allow-open')
 manifest.update(status='open_profile_checks_passed', mode='profile',
                 quad_sha256=sha(out/'band.obj'), step_sha256=sha(out/'surface.step'),
                 limitations=['Open thread section; no head or ends', 'Independent CAD import not checked'])


def planar(source, out, tolerance, manifest):
 triangles=stl_triangle_count(source)
 dense=manifest.get('faceted_input_sha256') is not None
 limit=DENSE_PLANAR_TRIANGLE_LIMIT if dense else PLANAR_TRIANGLE_LIMIT
 if not 4<=triangles<=limit:
  raise ConversionError('planar_triangle_limit', f'Planar STEP accepts 4–{limit} triangles (input: {triangles})')
 source=prepare_solid_topology(source,out,manifest)
 stage('planar')
 planar_out = out / 'planar'
 planar_out.mkdir()
 run(ROOT/'build/ou-check', source, planar_out/'source_intersections.json')
 run(sys.executable, ROOT/'tools/planar_step.py', source, planar_out, tolerance,
     *(['--dense-fallback'] if dense else []))
 for name in ('surface.step', 'surface_step_check.json', 'surface-preview.obj'):
  (planar_out/name).replace(out/name)
 step=out/'surface.step'
 _,entities=read_entities(step)
 check_shell(entities)
 if any(value for key,value in shell_edge_metrics(entities).items() if key!='closed_shells'):
  raise ConversionError('step_shell','Planar STEP shell is not closed and consistently oriented')
 manifest.update(status='planar_checks_passed', mode='planar',
                 step_sha256=sha(out/'surface.step'),
                 limitations=['Curved regions retain STL facets'])


def fitted_with_planar_fallback(source, out, tolerance, manifest, allow_fallback, seed_directory=None):
 try:
  fitted(source,out,tolerance,manifest,seed_directory=seed_directory)
 except subprocess.CalledProcessError as error:
  failures={'ou-nurbs-verify':('nurbs_tolerance','Smooth NURBS did not pass the distance check'),
            'ou-nurbs-fit':('nurbs_regularity','Smooth NURBS did not pass the regularity check')}
  failure=failures.get(Path(error.cmd[0]).name)
  if error.returncode!=3 or failure is None:
   raise
  reason, message=failure
  if not allow_fallback:
   raise ConversionError(reason,message) from error
  # Rebuild from the checked input. No geometry from the rejected fit is used.
  manifest.update(requested_mode='fitted',fallback_reason=reason)
  print(f'{message}. Rebuilding a faceted solid from the input STL.',flush=True)
  original=source
  if stl_triangle_count(source)>PLANAR_TRIANGLE_LIMIT:
   source,tolerance=prepare_dense_planar_fallback(source,out,tolerance,manifest)
  planar(source,out,tolerance,manifest)
  if source!=original:
   stats=json.loads((out/'surface_step_check.json').read_text())
   if stats['max_plane_offset_mm']>tolerance:
    raise ConversionError('repair_tolerance','Faceted STEP exceeded its remaining distance budget')


def prepare_dense_planar_fallback(source,out,tolerance,manifest):
 stage('simplify_fallback')
 blender=Path(os.environ.get('QUADLOOM_BLENDER','/Applications/Blender.app/Contents/MacOS/Blender'))
 plane_budget=min(.0001,tolerance*.1)
 expected=stl_topology(source)
 triangles=stl_triangle_count(source)
 attempts=[]
 manifest['faceted_attempts']=attempts
 rejection='distance'
 for target in dict.fromkeys(min(size,triangles) for size in (27000,54000,81000,DENSE_PLANAR_TRIANGLE_LIMIT)):
  candidate=out/f'faceted-{target}'
  candidate.mkdir()
  simplified=candidate/'input.stl'
  if target==triangles:
   shutil.copyfile(source,simplified)
  else:
   run(blender,'-b','--factory-startup','-t',blender_thread_limit(),'--python-exit-code',1,
       '-P',ROOT/'tools/check_internal_sheet.py','--','--simplify-only',source,simplified,target)
  actual=stl_topology(simplified)
  trial={'target':target,'triangles':stl_triangle_count(simplified)}
  attempts.append(trial)
  if (not actual['closed_oriented_edges'] or
      any(actual[key]!=expected[key] for key in ('components','euler'))):
   rejection='topology'
  else:
   checks=(('distance','ou-bounds',source,simplified,tolerance-plane_budget,candidate/'bounds.json'),
           ('intersections','ou-check',simplified,candidate/'intersections.json'))
   for rejection,tool,*args in checks:
    try:
     run(ROOT/'build'/tool,*args)
    except subprocess.CalledProcessError as error:
     if error.returncode!=3:
      raise
     break
   else:
    trial['status']='passed'
    accepted=out/'faceted_input.stl'
    simplified.replace(accepted)
    (candidate/'bounds.json').replace(out/'faceted_input_bounds.json')
    (candidate/'intersections.json').replace(out/'faceted_input_intersections.json')
    manifest.update(faceted_input_sha256=sha(accepted),faceted_input_triangles=trial['triangles'],
                    faceted_simplification_limit_mm=tolerance-plane_budget,faceted_step_plane_budget_mm=plane_budget)
    return accepted,plane_budget
  trial['status']=rejection
  print(f'Faceted target {target} rejected ({rejection}).',flush=True)
  simplified.unlink()
 if rejection=='topology':
  raise ConversionError('source_topology','Faceted fallback changed closed topology')
 if rejection=='intersections':
  raise ConversionError('faceted_intersections','Faceted fallback contains intersecting triangles')
 raise ConversionError('repair_tolerance','Faceted simplification did not meet the STL tolerance')


def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('source');p.add_argument('output_directory');p.add_argument('--quads',type=int,default=12000);p.add_argument('--tolerance',type=float,default=.25);p.add_argument('--sweeps',type=int,choices=range(1,101),default=40,metavar='1–100');p.add_argument('--mode',choices=('auto','quad','smooth','fitted','profile','planar'),default='auto');p.add_argument('--local-projection',action='store_true');p.add_argument('--flow',action='store_true',help=argparse.SUPPRESS);p.add_argument('--coarse-tolerance',type=float);p.add_argument('--scale-aware',action='store_true')
 p.add_argument('--quad-cage',type=Path,help='fit NURBS to an existing closed quad OBJ (--mode smooth)')
 p.add_argument('--fit-cage',action='store_true',help='fit the smooth limit surface to the STL before export')
 p.add_argument('--allow-planar-fallback',action='store_true',
                help='allow a checked faceted STEP when smooth NURBS fails distance or regularity checks')
 p.add_argument('--segmentation-seeds',type=Path,help='optional hash-matched layout meshes from DICOM segmentation')
 a=p.parse_args()
 if a.fit_cage and a.quad_cage is None:
  p.error('--fit-cage requires --quad-cage')
 if a.quad_cage is not None:
  if a.mode!='smooth':
   p.error('--quad-cage requires --mode smooth')
  if a.local_projection or a.scale_aware or a.coarse_tolerance is not None:
   p.error('--quad-cage supplies the finished quad mesh; remeshing options do not apply')
  a.quad_cage=a.quad_cage.resolve(strict=True)
 if not 0 < a.tolerance < float('inf'):
  p.error('--tolerance must be positive and finite')
 if a.coarse_tolerance is not None and not 0 < a.coarse_tolerance < float('inf'):
  p.error('--coarse-tolerance must be positive and finite')
 signal.signal(signal.SIGTERM,cancel_conversion)
 source=Path(a.source).resolve(strict=True);out=Path(a.output_directory).resolve();out.mkdir(parents=True,exist_ok=False)
 manifest={'status':'running','flow_guided':False,'source_sha256':sha(source),'tolerance_mm':a.tolerance,'g1_certified':False,'cad_import_verified':False,'started_utc':datetime.now(timezone.utc).isoformat()};record=out/'conversion.json'
 try:
  repaired_source = out / 'welded_input.stl'
  try:
   displacement = close_numerical_seams(source, repaired_source, a.tolerance)
  except ValueError as error:
   raise ConversionError('stl_format',str(error)) from error
  if displacement is not None:
   source = repaired_source
   a.tolerance -= displacement
   manifest.update(weld_max_displacement_mm=displacement, welded_input_sha256=sha(source),
                   effective_tolerance_mm=a.tolerance)
   print(f'Closed numerical STL seams; max displacement {displacement:.9g} mm.', flush=True)
  if a.mode in ('quad','smooth','fitted','auto'):
   cleaned_source=out/'cleaned_input.stl'
   cleanup=repair_microfacets(source,cleaned_source,a.tolerance)
   if cleanup is not None:
    source=cleaned_source
    a.tolerance-=cleanup['geometry_bound_mm']
    manifest.update(stl_microfacet_repair=cleanup,cleaned_input_sha256=sha(source),
                    effective_tolerance_mm=a.tolerance)
    print(f"Repaired microscopic STL defects: {cleanup}",flush=True)
   recover_tolerance=a.tolerance if a.mode!='quad' and a.quad_cage is None else None
   source=prepare_solid_topology(source,out,manifest,recover_tolerance)
   oriented=orient_stl(source,out)
   if oriented!=source:
    source=oriented
    manifest.update(input_winding_reversed=True,oriented_input_sha256=sha(source))
  if manifest.get('internal_sheet_triangles_removed'):
   manifest['requested_mode']=a.mode
   planar(source,out,a.tolerance,manifest)
   info=json.loads((out/'surface_step_check.json').read_text())
   margin=manifest.get('repair_step_plane_margin_mm',a.tolerance)
   if info['max_plane_offset_mm']>margin:
    raise ConversionError('repair_tolerance','Planar STEP exceeded the remaining tolerance')
  elif a.quad_cage is not None:
   shutil.copyfile(a.quad_cage,out/'quad.obj')
   manifest.update(external_quad_cage=True,quad_sha256=sha(out/'quad.obj'))
   fit_nurbs(source,out,manifest,a.tolerance,1,['--coons-clamp'],a.fit_cage)
  elif a.mode == 'fitted':
   fitted_with_planar_fallback(source,out,a.tolerance,manifest,a.allow_planar_fallback,a.segmentation_seeds)
  elif a.mode == 'quad':
   verified_quad(source, out, a, manifest, a.quads)
   manifest['mode'] = 'quad'
  elif a.mode == 'profile':
   helical_profile(source, out, manifest)
  elif a.mode == 'planar' or (a.mode == 'auto' and is_rectilinear(source)):
   planar(source, out, a.tolerance, manifest)
  else:
   try:
    smooth_with_refinement(source, out, a, manifest, a.quads)
   except subprocess.CalledProcessError as failure:
    if Path(failure.cmd[0]).name=='ou-global' and failure.returncode==4:
     manifest['fallback_reason']='atlas_face_budget'
     print('Atlas face budget reached. Trying QuadriFlow in normalized coordinates.',flush=True)
     fitted(source,out,a.tolerance,manifest,normalize=True)
    elif a.mode == 'smooth':
     raise
    else:
     retry_quads = max(100, a.quads // 2)
     if failure.returncode == 3 and retry_quads < a.quads:
      rejected = out / 'rejected_smooth'
      rejected.mkdir()
      for artifact in out.iterdir():
       if artifact.is_file() and artifact.name.startswith(('quad', 'surface')):
        artifact.rename(rejected / artifact.name)
      print(f'Retrying smooth reconstruction with target {retry_quads} quads.', flush=True)
      try:
       smooth(source, out, a, manifest, retry_quads)
      except subprocess.CalledProcessError:
       planar(source, out, a.tolerance, manifest)
     else:
      planar(source, out, a.tolerance, manifest)
  if a.mode not in ('quad','profile') and manifest.get('mode')!='fitted':
   verify_cad(out,manifest)
 except Exception as e:
  if isinstance(e,ConversionError):
   manifest['error_code']=e.code
  manifest.update(status='cancelled' if cancelled else 'failed',error=str(e));raise
 finally:
  manifest['finished_utc']=datetime.now(timezone.utc).isoformat();record.write_text(json.dumps(manifest,indent=2)+'\n')
 stage('done')
 if a.mode == 'quad':
  print('Verified quad OBJ:', out/'quad.obj')
 else:
  print('Experimental STEP:', out/'surface.step')
 print('Mode:', manifest.get('mode', 'smooth'))
if __name__=='__main__':main()
