#!/usr/bin/env python3
"""csARM phone APK / emulator depot: pick the pak01_*.vpk set (round 368).

Round 367 verdict (run 47902299434): the world rendered BLACK because 116
de_mirage VTFs (brick/concrete/plaster/wood/tile/metal/detail/sprites/vgui)
live in pak01 chunks that were never staged.  The old logic classified only
'de_mirage'-named paths as mandatory (12 chunks, 8.3% mirage bytes) and
filled the rest with a single lowest-index chunk.

New data-driven set:
  - MIRAGE CORE  : chunks with >= 20 MiB of de_mirage-named content (095/049/073)
  - REQUIRED     : chunks that carry the 116 VTFs the engine asked for in
                   run 367 + skybox (116 jungle, 132 sky_dust) + weapon
                   viewmodel materials (063) + weapon sounds (134)
                   + panorama icons (178 — 652 svg incl. all icons/ui)
  - FILL         : remaining budget spent on chunks ranked by loose
                   materials/*.vtf weight (world textures first)

Usage: vpk_phone_set.py <pak01_dir.vpk> <target_gib> [out_list.txt]
"""
import struct, sys, collections

# derived from run 367 console "Error reading material data" list (116 VTFs)
# + vpk cross-reference; see scripts/vpk_chunk_analysis.py in the workspace.
REQUIRED_CHUNKS = [
    # world material library for de_mirage (brick, concrete, plaster, wood,
    # tile, stone, metal, detail, decals, sprites/hud, vgui, cs_italy, dust)
    2, 3, 4, 6, 20, 28, 53, 70, 74, 79, 87, 92, 114, 126, 127, 138, 149, 182, 201,
    # skybox: de_mirage 'jungle' + dust/vertigo_hdr variants
    116, 132,
    # (r379: 63 dropped — weapon viewmodel materials, 174 MiB — to keep the
    # big-stage under the 4GB zip32 boundary after adding 020/074 in r378;
    # viewmodels degrade to error.mdl via the r371 Warning patch)
    # weapon sounds (sound/weapons)
    134,
    # panorama icons: 652 svg incl. materials/panorama/images/icons/ui/*
    178,
    # scripts/game_sounds_manifest.txt + 70 game_sounds scripts (run 369:
    # without it LoadGameSoundManifest() hit the upstream Error() branch and
    # the engine exited; also see the r369b Warning patch)
    203,
    # (r379: 88 dropped — props_foliage/cs_havana models, 128 MiB — same
    # 4GB zip32 budget as 63; models degrade to error.mdl)
    # run 370: shared critical chunk - models/error.mdl fallback, player
    # models, flashlight001/lightsprite/glasswindow048a engine textures
    125,
    # (r372b: chunks 67/170/172 dropped — props_foliage rest, decals,
    # scoreboard HUD sheets — to keep the phone APK under the 4GB zip32
    # boundary; run 372 died in zipalign on a 4.2GB big-stage.  Missing
    # models degrade to error.mdl (chunk 125) via the r371 Warning patch.)
]

def parse_dir(path):
    data = open(path, 'rb').read()
    magic, version, tree_size = struct.unpack_from('<III', data, 0)
    assert magic == 0x55aa1234, f'not a vpk dir: {magic:#x}'
    off = 12 + 16 if version == 2 else 12
    def cstr(buf, p):
        e = buf.index(b'\x00', p)
        return buf[p:e].decode('utf-8', 'replace'), e + 1
    files = []
    pos = off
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
                pos += preload
                files.append((f'{path_}/{name}.{ext}', ai, sz))
    return files

def main():
    vpk, target_gib = sys.argv[1], float(sys.argv[2])
    out_list = sys.argv[3] if len(sys.argv) > 3 else None
    files = parse_dir(vpk)
    print(f'dir entries: {len(files)}')

    tot = collections.defaultdict(int)      # chunk -> all bytes
    mir = collections.defaultdict(int)      # chunk -> de_mirage bytes
    matvtf = collections.defaultdict(int)   # chunk -> materials/*.vtf bytes
    for p, a, s in files:
        if a == 0x7fff:
            continue
        tot[a] += s
        pl = p.lower()
        if 'de_mirage' in pl:
            mir[a] += s
        if pl.startswith('materials/') and pl.endswith('.vtf'):
            matvtf[a] += s

    # 1) mirage core: real mirage content carriers
    core = sorted(a for a in tot if mir[a] >= 20 * 2**20)
    # 2) required world/weapon/sky/icon chunks (verified against the dir vpk)
    req = [a for a in REQUIRED_CHUNKS if a in tot]
    missing_req = [a for a in REQUIRED_CHUNKS if a not in tot]
    if missing_req:
        print(f'WARNING: required chunks not in this depot: {missing_req}')
    chosen = sorted(set(core) | set(req))
    used = sum(tot[a] for a in chosen)

    # 3) fill remaining budget with material-heavy chunks (world textures)
    budget = target_gib * 1024**3
    if used < budget:
        fill = sorted((a for a in tot if a not in chosen),
                      key=lambda a: -matvtf[a])
        for a in fill:
            if matvtf[a] <= 0:
                continue
            if used + tot[a] > budget:
                continue
            chosen.append(a); used += tot[a]

    chosen.sort()
    print(f'chosen {len(chosen)} chunks, payload {used/1024**3:.2f} GiB (target {target_gib})')
    print('mirage core:', [f'{a:03d}' for a in core])
    print('required   :', ' '.join(f'{a:03d}' for a in req))
    fill = [a for a in chosen if a not in core and a not in req]
    print('fill       :', ' '.join(f'{a:03d}' for a in fill) or '(none)')
    names = [f'pak01_{a:03d}.vpk' for a in chosen]
    print('files:', ' '.join(names))
    if out_list:
        with open(out_list, 'w') as f:
            f.write('\n'.join(names) + '\n')
        print('list written:', out_list)

if __name__ == '__main__':
    main()
