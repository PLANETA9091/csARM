#!/usr/bin/env python3
"""csARM phone APK: pick the pak01_*.vpk set that fits a target size.

Parses cstrike/pak01_dir.vpk (CS:GO legacy 1.38.8.1, VPK v2 multi-chunk):
  - chunks that carry de_mirage content are MANDATORY
  - chunks with the shared assets every map precaches (players, weapons,
    particles, sounds, resource) rank next by useful weight
  - remaining budget is filled with the lowest-indexed chunks (general
    materials/textures first) so the APK carries ~2 GB of real content

Usage: vpk_phone_set.py <pak01_dir.vpk> <target_gib> [out_list.txt]
Prints the chosen pak01_### list (no dir — it ships from the repo) and, when
an output path is given, one filename per line for the CI unzip step.
"""
import struct, sys, collections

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

def classify(path):
    p = path.lower()
    if 'de_mirage' in p:
        return 'mirage'
    if ('materials/models/player' in p or 'models/player' in p or
        'materials/models/weapons' in p or 'models/weapons' in p or
        'sound/weapons' in p or 'sound/bots' in p or 'sound/player' in p or
        'materials/particles' in p or p.startswith('particles/') or
        'materials/effects' in p or 'materials/environment' in p or
        'sound/physics' in p or 'sound/ambient' in p or
        'materials/dev/' in p or 'materials/vgui' in p or
        p.startswith('resource/')):
        return 'base'
    return 'other'

def main():
    vpk, target_gib = sys.argv[1], float(sys.argv[2])
    out_list = sys.argv[3] if len(sys.argv) > 3 else None
    files = parse_dir(vpk)
    print(f'dir entries: {len(files)}')
    cls_by_arch = collections.defaultdict(lambda: collections.Counter())
    sz_by_arch = collections.defaultdict(lambda: collections.Counter())
    for p, a, s in files:
        cls_by_arch[a][classify(p)] += 1
        sz_by_arch[a][classify(p)] += s

    dirs_chunks = [a for a in cls_by_arch if a == 0x7fff]
    print(f'dir-embedded (0x7fff) files: {sum(cls_by_arch[0x7fff].values())}')
    real = [a for a in cls_by_arch if a != 0x7fff]
    mirage = [a for a in real if sz_by_arch[a]['mirage'] > 0]
    base = [a for a in real if a not in mirage and sz_by_arch[a]['base'] > 0]
    other = [a for a in real if a not in mirage and a not in base]
    mirage.sort(key=lambda a: -sz_by_arch[a]['mirage'])
    base.sort(key=lambda a: -(sz_by_arch[a]['mirage'] + sz_by_arch[a]['base']))
    other.sort()
    budget = target_gib * 1024 ** 3
    chosen, used = [], 0
    for a in mirage:
        chosen.append((a, 'mirage')); used += sum(sz_by_arch[a].values())
    for a in base:
        total = sum(sz_by_arch[a].values())
        if used + total > budget * 0.92:
            continue
        chosen.append((a, 'base')); used += total
    for a in other:
        total = sum(sz_by_arch[a].values())
        if used + total > budget:
            continue
        chosen.append((a, 'other')); used += total
    ids = [a for a, _ in chosen]
    names = [f'pak01_{a:03d}.vpk' for a in ids]
    print(f'chosen {len(ids)} chunks, payload {used/1024**3:.2f} GiB (target {target_gib})')
    print('mirage chunks:', [f'{a:03d}' for a in mirage])
    print('base chunks :', len([x for x, t in chosen if t == 'base']))
    print('fill chunks :', len([x for x, t in chosen if t == 'other']))
    print('files:', ' '.join(names))
    if out_list:
        with open(out_list, 'w') as f:
            f.write('\n'.join(names) + '\n')
        print('list written:', out_list)

if __name__ == '__main__':
    main()
