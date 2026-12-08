#!/usr/bin/env python3
"""Package BRSH Ruler's verified AP214 part exports as independent STEP roots."""
import json
import re
import sys
from pathlib import Path


RECORD = re.compile(r"#(\d+)=(.*);\n")
STRING = r"'(?:[^']|'')*'"
PRODUCT = re.compile(rf"^PRODUCT\({STRING},{STRING},")
SOLID = re.compile(rf"^MANIFOLD_SOLID_BREP\({STRING},")
REFERENCE = re.compile(rf"{STRING}|#(\d+)")
HEADER = (
    "ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('BRSH Ruler parts'),'2;1');\n"
    "FILE_NAME('assembly.step','',('BRSH lab'),('BRSH lab'),'BRSH Ruler','BRSH Ruler','');\n"
    "FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));\nENDSEC;\nDATA;\n"
)


def step_name(name):
    if all(' ' <= character <= '~' for character in name):
        return "'" + name.replace("\\", "\\\\").replace("'", "''") + "'"
    if all(ord(character) <= 0xffff for character in name):
        width, code = 4, 2
    else:
        width, code = 8, 4
    encoded = ''.join(f'{ord(character):0{width}X}' for character in name)
    return f"'\\X{code}\\{encoded}\\X0\\'"


def append_part(stream, path, name, part_id, offset):
    def renumber(match):
        return f"#{int(match[1]) + offset}" if match[1] is not None else match[0]

    products = solids = roots = count = 0
    with Path(path).open(encoding='ascii') as part:
        if next(part, None) != 'ISO-10303-21;\n':
            raise ValueError('Expected a BRSH Ruler STEP file')
        for line in part:
            if line == 'DATA;\n':
                break
        for line in part:
            if line == 'ENDSEC;\n':
                break
            record = RECORD.fullmatch(line)
            count += 1
            if record is None or int(record[1]) != count:
                raise ValueError('Unexpected BRSH Ruler STEP record')
            entity = record[2]
            product = PRODUCT.match(entity)
            solid = SOLID.match(entity)
            if product:
                entity = f"PRODUCT('part-{part_id}',{name}," + entity[product.end():]
                products += 1
            elif solid:
                entity = f"MANIFOLD_SOLID_BREP({name}," + entity[solid.end():]
                solids += 1
            elif entity.startswith('SHAPE_DEFINITION_REPRESENTATION('):
                roots += 1
            stream.write(f'#{count + offset}={REFERENCE.sub(renumber, entity)};\n')
        if (products, solids, roots) != (1, 1, 1) or next(part, None) != 'END-ISO-10303-21;\n':
            raise ValueError('Expected exactly one verified solid per part')
    return offset + count


def assemble(parts, output):
    if not parts:
        raise ValueError('No converted parts to export')
    with Path(output).open('x', encoding='ascii') as stream:
        stream.write(HEADER)
        offset = 0
        for part_id, part in enumerate(parts, start=1):
            offset = append_part(stream, part['path'], step_name(part['name']), part_id, offset)
        stream.write('ENDSEC;\nEND-ISO-10303-21;\n')


if __name__ == '__main__':
    with Path(sys.argv[1]).open(encoding='utf-8') as manifest:
        assemble(json.load(manifest), sys.argv[2])
