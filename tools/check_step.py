#!/usr/bin/env python3
"""Independent structural/geometric checks for OU's emitted P21 subset, not a CAD kernel."""
import sys,re,json,math,hashlib
from pathlib import Path
TOKEN=re.compile(r"\s*(#[0-9]+|'(?:[^']|'')*'|\.[A-Z_]+\.|[A-Z_][A-Z_0-9]*|[+-]?(?:\d+\.?\d*|\.\d+)(?:[Ee][+-]?\d+)?|[(),$*])")
def args(text):
 tokens=TOKEN.findall(text);i=0
 def parse():
  nonlocal i
  t=tokens[i];i+=1
  if t=='(':
   a=[]
   while tokens[i]!=')':
    a.append(parse())
    if tokens[i]==',':i+=1
   i+=1;return a
  if t.startswith('#'):return ('ref',int(t[1:]))
  if t[0] in "+-0123456789":return float(t)
  return t
 return parse()
def read_entities(path):
 data=Path(path).read_text();records={int(k):v for k,v in re.findall(r'#(\d+)=(.*?);',data,re.S)}
 if not data.startswith('ISO-10303-21;') or not data.rstrip().endswith('END-ISO-10303-21;'):raise ValueError('P21 envelope')
 for entity in records.values():
  for k in re.findall(r'#(\d+)',entity):
   if int(k) not in records:raise ValueError('Dangling reference')
 entities={}
 for k,v in records.items():
  m=re.match(r'([A-Z_0-9]+)(\(.*\))$',v,re.S)
  if m:entities[k]=(m[1],args(m[2]))
 return data,entities

def closed_shell_edges(path):
    """Count uses of each edge in the shells referenced by exported solids."""
    return shell_edge_metrics(read_entities(path)[1])


def shell_edge_metrics(entities):
    shells = {values[1][1] for name, values in entities.values()
              if name == 'MANIFOLD_SOLID_BREP'}
    if not shells:
        raise ValueError('STEP has no manifold solid')
    metrics = dict(closed_shells=len(shells), boundary_edges=0,
                   non_manifold_edges=0, inconsistent_edge_orientation=0)
    for shell in shells:
        kind, values = entities[shell]
        if kind != 'CLOSED_SHELL' or not values[1]:
            raise ValueError('Expected a nonempty CLOSED_SHELL')
        uses = {}
        for _, face_id in values[1]:
            kind, face = entities[face_id]
            if kind not in ('ADVANCED_FACE', 'FACE_SURFACE'):
                raise ValueError('Unexpected shell face')
            for _, bound_id in face[1]:
                _, bound = entities[bound_id]
                _, loop = entities[bound[1][1]]
                for _, oriented_id in loop[1]:
                    kind, oriented = entities[oriented_id]
                    if kind != 'ORIENTED_EDGE' or entities[oriented[3][1]][0] != 'EDGE_CURVE':
                        raise ValueError('Unexpected oriented edge')
                    forward = (oriented[4] == '.T.') == (bound[2] == '.T.')
                    uses.setdefault(oriented[3][1], []).append(forward)
        metrics['boundary_edges'] += sum(len(edge) == 1 for edge in uses.values())
        metrics['non_manifold_edges'] += sum(len(edge) > 2 for edge in uses.values())
        metrics['inconsistent_edge_orientation'] += sum(
            len(edge) == 2 and edge[0] == edge[1] for edge in uses.values())
    return metrics

def check_shell(entities, allow_open=False):
    model_kind = 'SHELL_BASED_SURFACE_MODEL' if allow_open else 'MANIFOLD_SOLID_BREP'
    other_kind = 'MANIFOLD_SOLID_BREP' if allow_open else 'SHELL_BASED_SURFACE_MODEL'
    models = [(key, values) for key, (kind, values) in entities.items() if kind == model_kind]
    if len(models) != 1 or any(kind == other_kind for kind, _ in entities.values()):
        raise ValueError(f'Expected exactly one {model_kind}')
    model_id, model = models[0]
    representation_kind = ('MANIFOLD_SURFACE_SHAPE_REPRESENTATION' if allow_open
                           else 'ADVANCED_BREP_SHAPE_REPRESENTATION')
    representations = {key for key, (kind, values) in entities.items()
                       if kind == representation_kind and ('ref', model_id) in values[1]}
    if not any(kind == 'SHAPE_DEFINITION_REPRESENTATION' and values[1][1] in representations
               for kind, values in entities.values()):
        raise ValueError('STEP model is not linked to its shape definition')
    shells = model[1] if allow_open else [model[1]]
    if len(shells) != 1:
        raise ValueError('Expected exactly one exported shell')
    shell_id = shells[0][1]
    shell_kind = 'OPEN_SHELL' if allow_open else 'CLOSED_SHELL'
    kind, shell = entities[shell_id]
    if kind != shell_kind:
        raise ValueError(f'Expected {shell_kind}')
    faces = {key for key, (name, _) in entities.items() if name == 'ADVANCED_FACE'}
    refs = shell[1]
    if not faces or len(refs) != len(faces) or {ref[1] for ref in refs} != faces:
        raise ValueError('Shell must reference every exported face exactly once')


def check(path,patch_json=None,allow_open=False):
 data,entities=read_entities(path)
 check_shell(entities, allow_open)
 def entity(ref,kind):
  name,a=entities[ref[1]]
  if name!=kind:raise ValueError(f'Expected {kind}, got {name}')
  return a
 def point(ref):return entity(ref,'CARTESIAN_POINT')[1]
 def distance(a,b):return math.sqrt(sum((x-y)**2 for x,y in zip(a,b)))
 def curve(ref):
  a=entity(ref,'B_SPLINE_CURVE_WITH_KNOTS')
  if a[1]!=3 or sum(a[6])!=len(a[2])+4:raise ValueError('Curve degree/knots')
  return [point(p) for p in a[2]]
 uses={};gap=0;faces=0;surfaces=0;cp_deviation=0;patch_index=0
 patches=json.loads(Path(patch_json).read_text())["patches"] if patch_json else None
 for k,(name,a) in entities.items():
  if name=='B_SPLINE_SURFACE_WITH_KNOTS':
   surfaces+=1
   if patches is not None:
    grid=[[point(p) for p in row] for row in a[3]];blocks=(len(grid)-1)//3
    if len(grid)!=3*blocks+1 or len(grid[0])!=len(grid):raise ValueError('Unexpected block shape')
    for y in range(blocks):
     for x in range(blocks):
      original=patches[patch_index];patch_index+=1
      for j in range(4):
       for i in range(4):cp_deviation=max(cp_deviation,distance(grid[3*x+i][3*y+j],original[4*j+i]))
   if a[1:3]!=[3,3] or sum(a[8])!=len(a[3])+4 or sum(a[9])!=len(a[3][0])+4:raise ValueError('Surface degree/knots')
  if name!='ADVANCED_FACE':continue
  faces+=1
  if a[3]!='.T.':raise ValueError('Unexpected face orientation')
  surface=entity(a[2],'B_SPLINE_SURFACE_WITH_KNOTS');grid=[[point(p) for p in row] for row in surface[3]]
  expected=[ [row[0] for row in grid],grid[-1], [row[-1] for row in grid][::-1],grid[0][::-1] ]
  bound=entity(a[1][0],'FACE_OUTER_BOUND');loop=entity(bound[1],'EDGE_LOOP')[1]
  if len(loop)!=4:raise ValueError('Non quad block loop')
  endpoints=[]
  for j,r in enumerate(loop):
   oe=entity(r,'ORIENTED_EDGE');eid=oe[3][1];edge=entity(oe[3],'EDGE_CURVE');cp=curve(edge[3]);forward=oe[4]=='.T.';uses.setdefault(eid,[]).append(forward)
   p0=point(entity(edge[1],'VERTEX_POINT')[1]);p1=point(entity(edge[2],'VERTEX_POINT')[1]);gap=max(gap,distance(cp[0],p0),distance(cp[-1],p1))
   if not forward:cp=cp[::-1];p0,p1=p1,p0
   endpoints.append((p0,p1))
   if len(cp)!=len(expected[j]):raise ValueError('Boundary control size')
   gap=max(gap,max(distance(p,q) for p,q in zip(cp,expected[j])))
  for j in range(4):gap=max(gap,distance(endpoints[j][1],endpoints[(j+1)%4][0]))
 boundary_edges=sum(len(v)==1 for v in uses.values())
 if allow_open:
  if not boundary_edges:
   raise ValueError('Expected an open surface shell')
 if any((len(v)==1 and not allow_open) or len(v)>2 or
        (len(v)==2 and v[0]==v[1]) for v in uses.values()):
  raise ValueError('Non manifold/orientation edge use')
 if not faces or gap>1e-7:raise ValueError(f'Seam mismatch {gap}')
 if patches is not None and (patch_index!=len(patches) or cp_deviation>1e-9):raise ValueError('STEP differs from fitted patches')
 return {'patch_control_comparison_mm':cp_deviation if patches is not None else None,'structural_checks_passed':True,'faces':faces,'surfaces':surfaces,'shared_edges':len(uses)-boundary_edges,'boundary_edges':boundary_edges,'max_boundary_control_gap_mm':gap,'sha256':hashlib.sha256(data.encode()).hexdigest(),'limitations':'Own emitted P21 subset only; no full CAD validity, intersection or G1 certificate'}

def bezier_edge_spans(control, multiplicities, values):
    """Expand a cubic B-spline edge to cubic Bezier spans by knot insertion."""
    multiplicities = [int(count) for count in multiplicities]
    knots = [value for value, count in zip(values, multiplicities) for _ in range(count)]
    for value, count in zip(values[1:-1], multiplicities[1:-1]):
        while count < 3:
            span = knots.index(value) + count - 1
            left = span - 3
            right = span - count
            inserted = list(control[:left + 1])
            for i in range(left + 1, right + 1):
                alpha = (value - knots[i]) / (knots[i + 3] - knots[i])
                inserted.append(tuple(a * (1 - alpha) + b * alpha
                                      for a, b in zip(control[i - 1], control[i])))
            control = inserted + control[right:]
            knots.insert(span + 1, value)
            count += 1
    return [control[i:i + 4] for i in range(0, len(control) - 1, 3)]


def check_grouped(path):
    """Check trimmed spline grids and plane loops in a grouped closed solid."""
    data, entities = read_entities(path)

    def get(reference, kind):
        actual, values = entities[reference[1]]
        if actual != kind:
            raise ValueError(f'Expected {kind}, got {actual}')
        return values

    def point(reference):
        return get(reference, 'CARTESIAN_POINT')[1]

    def distance(a,b):
        return math.dist(a,b)

    uses = {}
    max_gap = 0.
    planes = splines = 0
    sheet_spans = []
    spline_controls = 0
    all_faces = {k for k,(kind,_) in entities.items() if kind=='ADVANCED_FACE'}
    check_shell(entities)

    for fid in all_faces:
        _,face=entities[fid]
        if face[3]!='.T.':
            raise ValueError('Unexpected face orientation')
        kind, surface=entities[face[2][1]]
        perimeter=[]
        if kind=='B_SPLINE_SURFACE_WITH_KNOTS':
            splines+=1
            grid=[[point(p) for p in column] for column in surface[3]]
            u_mult, v_mult, u_knots, v_knots = surface[8:12]
            if (surface[1:3]!=[3,3] or not grid or not grid[0] or
                any(len(column)!=len(grid[0]) for column in grid) or
                sum(u_mult)!=len(grid)+4 or sum(v_mult)!=len(grid[0])+4 or
                any(len(mult)!=len(knots) or len(knots)<2 or
                    any(a>=b for a,b in zip(knots,knots[1:])) or
                    mult[0]!=4 or mult[-1]!=4 or any(n not in (1,2,3) for n in mult[1:-1])
                    for mult,knots in ((u_mult,u_knots),(v_mult,v_knots)))):
                raise ValueError('Unexpected composite spline knots')
            sheet_spans.append((len(u_knots)-1,len(v_knots)-1))
            spline_controls += len(grid)*len(grid[0])
            bottom = bezier_edge_spans([col[0] for col in grid], u_mult, u_knots)
            right = bezier_edge_spans(grid[-1], v_mult, v_knots)
            top = bezier_edge_spans([col[-1] for col in grid], u_mult, u_knots)
            left = bezier_edge_spans(grid[0], v_mult, v_knots)
            perimeter.extend(bottom + right)
            perimeter.extend(span[::-1] for span in reversed(top))
            perimeter.extend(span[::-1] for span in reversed(left))
        elif kind=='PLANE':
            planes+=1
            axis=get(surface[1],'AXIS2_PLACEMENT_3D')
            origin=point(axis[1])
            normal=get(axis[2],'DIRECTION')[1]
        else:
            raise ValueError(f'Unsupported grouped face surface {kind}')

        outer=0
        for bound_ref in face[1]:
            bkind,bound=entities[bound_ref[1]]
            if bkind=='FACE_OUTER_BOUND': outer+=1
            elif bkind!='FACE_BOUND': raise ValueError('Invalid face boundary')
            if bound[2]!='.T.': raise ValueError('Unexpected face boundary orientation')
            loop=get(bound[1],'EDGE_LOOP')[1]
            endpoints=[]
            for edge_ref in loop:
                oe=get(edge_ref,'ORIENTED_EDGE')
                edge=get(oe[3],'EDGE_CURVE')
                same=oe[4]=='.T.'
                vertices=edge[1:3]
                geometry=get(edge[3],'B_SPLINE_CURVE_WITH_KNOTS')
                if geometry[1]!=3 or len(geometry[2])!=4 or edge[4]!='.T.':
                    raise ValueError('Unexpected grouped edge curve')
                control=[point(p) for p in geometry[2]]
                for p,vertex in zip((control[0],control[-1]),vertices):
                    max_gap=max(max_gap,distance(p,point(get(vertex,'VERTEX_POINT')[1])))
                uses.setdefault(oe[3][1],[]).append(same)
                if not same: control.reverse();vertices.reverse()
                endpoints.append(vertices)
                if kind=='PLANE':
                    max_gap=max(max_gap,*(abs(sum((x-y)*v for x,y,v in zip(p,origin,normal)))
                                         for p in control))
                else:
                    error, match=min((max(distance(p,q) for p,q in zip(control,c)),i)
                                     for i,c in enumerate(perimeter))
                    max_gap=max(max_gap,error)
                    perimeter.pop(match)
            if not endpoints or any(a[1]!=b[0] for a,b in zip(endpoints,endpoints[1:]+endpoints[:1])):
                raise ValueError('Grouped edge loop does not close')
        if outer!=1 or perimeter:
            raise ValueError('Grouped face is missing part of its boundary')
    if not all_faces or any(len(used)!=2 or used[0]==used[1] for used in uses.values()):
        raise ValueError('Grouped solid has an unpaired, duplicate or misoriented edge')
    if max_gap>1e-7:
        raise ValueError(f'Grouped boundary mismatch {max_gap}')
    largest = max(sheet_spans,key=lambda span: span[0]*span[1],default=(0,0))
    return {'largest_sheet_spans':largest,'sheets_at_least_16_quads':sum(u*v>=16 for u,v in sheet_spans),
            'structural_checks_passed':True,'faces':len(all_faces),'spline_faces':splines,
            'spline_control_points':spline_controls,
            'plane_faces':planes,'boundary_edges':0,'shared_edges':len(uses),
            'max_boundary_control_gap_mm':max_gap,'sha256':hashlib.sha256(data.encode()).hexdigest(),
            'limitations':'Own emitted P21 subset only; no full CAD validity, intersection or G1 certificate'}

if __name__=='__main__':
 try:
  cli=[arg for arg in sys.argv[1:] if arg not in ('--allow-open','--grouped')]
  result=check_grouped(cli[0]) if '--grouped' in sys.argv else check(cli[0],cli[2] if len(cli)>2 else None,'--allow-open' in sys.argv)
  print(json.dumps(result,indent=2))
  if len(cli)>1:
   with open(cli[1],'x') as f:json.dump(result,f,indent=2)
 except Exception as e:print(f'FAIL: {e}',file=sys.stderr);sys.exit(1)
