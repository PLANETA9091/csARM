#!/usr/bin/env python3
"""csARM r384l: extract the loose patch pack from the full depot.

Run 392 asked for 47 textures + 8 ambient wavs that live in chunks the
phone/depot staging never stages (each chunk 24-167 MiB, the wanted files
total ~4.3 MiB).  This script reads pak01_dir.vpk + the chunk vpks straight
from the FULL depot ($SRC, the game-content release tree with all 204
chunks) and writes those files LOOSE into the push tree ($PUSH/cstrike).
Loose files override pak01 entries in Source, so the engine finds them.

Usage: extract_loose_patch.py <SRC> <PUSH>
  SRC  - depot root containing cstrike/pak01_dir.vpk + cstrike/pak01_NNN.vpk
  PUSH - staging root; files go under <PUSH>/cstrike/<original path>
"""
import os, struct, sys

SRC, PUSH = sys.argv[1], sys.argv[2]
dst_root = os.path.join(PUSH, 'cstrike')

# run 392 console: 47 'Error unserializing VTF' + 8 missing ambient wavs
WANT = '''materials/decals/prodplatea.vtf
materials/decals/rock/rock01.vtf
materials/decals/rock/rock02.vtf
materials/decals/rock/rock03.vtf
materials/decals/rock/rock04.vtf
materials/decals/rubber/rubber1.vtf
materials/decals/rubber/rubber2.vtf
materials/decals/rubber/rubber3.vtf
materials/decals/rubber/rubber4.vtf
materials/decals/rug_green01.vtf
materials/decals/sanddecal01.vtf
materials/decals/sanddecal02.vtf
materials/decals/scorch1.vtf
materials/decals/sheetrock/sheetrock1.vtf
materials/decals/sheetrock/sheetrock2.vtf
materials/decals/sheetrock/sheetrock3.vtf
materials/decals/sheetrock/sheetrock4.vtf
materials/decals/simpleshadow.vtf
materials/decals/stain01.vtf
materials/decals/tile/tile1.vtf
materials/decals/tile/tile2.vtf
materials/decals/tile/tile3.vtf
materials/decals/tile/tile4.vtf
materials/decals/tile/tile5.vtf
materials/decals/tile/tile6.vtf
materials/decals/trash_00.vtf
materials/decals/trashdecal01a.vtf
materials/decals/trashdecal01b.vtf
materials/decals/trashdecal02a.vtf
materials/decals/trashdecal03a.vtf
materials/decals/trashdecal04a.vtf
materials/decals/trashdecal05a.vtf
materials/decals/upholstery/upholstery1.vtf
materials/decals/upholstery/upholstery2.vtf
materials/decals/upholstery/upholstery3.vtf
materials/decals/upholstery/upholstery4.vtf
materials/decals/win_rectang.vtf
materials/decals/win_square.vtf
materials/decals/wood/shot1.vtf
materials/decals/wood/shot2.vtf
materials/decals/wood/shot3.vtf
materials/decals/wood/shot4.vtf
materials/hud/scoreboard_mvp.vtf
materials/models/props/cs_italy/hpe_italy_pipe_wall.vtf
materials/models/props/de_nuke/hr_nuke/metal_railing_001/metal_railing_cube.vtf
materials/models/props_c17/furniturecouch001a.vtf
materials/models/props_interiors/furniture_couch02a.vtf
sound/ambient/atmosphere/corridor_room_tone_01.wav
sound/ambient/atmosphere/desert_lp_01_light_wind.wav
sound/ambient/atmosphere/desert_lp_05_light_wind_gusts.wav
sound/ambient/atmosphere/desert_lp_08_light_wind_gusts.wav
sound/ambient/atmosphere/desert_lp_09_med_wind.wav
sound/ambient/misc/wood2.wav
sound/ambient/wind/wind_gust_08.wav
sound/ambient/wind/wind_gust_10_01.wav'''.split()

want = set(p.lower() for p in WANT)
dirvpk = os.path.join(SRC, 'cstrike', 'pak01_dir.vpk')
data = open(dirvpk, 'rb').read()
magic, version, tree_size = struct.unpack_from('<III', data, 0)
assert magic == 0x55aa1234, f'not a vpk dir: {magic:#x}'
off = 12 + 16 if version == 2 else 12

def cstr(buf, p):
    e = buf.index(b'\x00', p)
    return buf[p:e].decode('utf-8', 'replace'), e + 1

found, pos = {}, off
while True:
    ext, pos = cstr(data, pos)
    if not ext:
        break
    while True:
        path_, pos = cstr(data, pos)
        if not path_:
            break
        while True:
            name, pos = cstr(data, pos)
            if not name:
                break
            crc, preload, ai, fo, sz = struct.unpack_from('<IHHII', data, pos)
            pos += 16
            term, = struct.unpack_from('<H', data, pos)
            pos += 2
            if term == 0x7fff:
                ai, fo = struct.unpack_from('<HI', data, pos)
                pos += 6
            rel = f'{path_}/{name}.{ext}'
            if rel.lower() in want:
                found[rel.lower()] = (rel, ai, fo, sz, preload, pos - preload)
            pos += preload

ok = miss = 0
chunks = {}
for rel_lo, (rel, ai, fo, sz, preload, pre_off) in sorted(found.items()):
    out = os.path.join(dst_root, rel.replace('/', os.sep))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    parts = []
    if preload:
        parts.append(data[pre_off:pre_off + preload])
    if sz and ai != 0x7fff:
        chunk_path = os.path.join(SRC, 'cstrike', f'pak01_{ai:03d}.vpk')
        if chunk_path not in chunks:
            chunks[chunk_path] = open(chunk_path, 'rb')
        chunks[chunk_path].seek(fo)
        parts.append(chunks[chunk_path].read(sz))
    if parts:
        open(out, 'wb').write(b''.join(parts))
        ok += 1
for f in chunks.values():
    f.close()
for line in want:
    if line not in found:
        print(f'  r384l: NOT IN DEPOT: {line}')
        miss += 1
print(f'r384l loose patch pack: {ok} written, {miss} missed -> {dst_root}')
