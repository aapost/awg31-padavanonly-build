#!/usr/bin/env python3
"""Compare loadable ELF64 sections and canonical RELA targets, ignoring debug/symbol index layout."""
import hashlib, json, pathlib, struct, sys

def digest(x):
    return hashlib.sha256(x).hexdigest()

def fingerprint(p):
    b = pathlib.Path(p).read_bytes()
    if b[:7] != b'\x7fELF\x02\x01\x01':
        raise ValueError('Expected little endian ELF64')
    typ, machine = struct.unpack_from('<HH', b, 16)
    if (typ, machine) != (1, 183):
        raise ValueError('Expected AArch64 ET_REL')
    shoff = struct.unpack_from('<Q', b, 40)[0]
    entsize, n, names = struct.unpack_from('<HHH', b, 58)
    if entsize != 64 or not n or names >= n or shoff + n*64 > len(b):
        raise ValueError('Invalid or extended section table')
    sections = [struct.unpack_from('<IIQQQQIIQQ', b, shoff+64*i) for i in range(n)]
    def data(i):
        s = sections[i]
        if s[1] == 8: return b''  # NOBITS, size separately recorded
        if s[4]+s[5] > len(b): raise ValueError('Truncated section')
        return b[s[4]:s[4]+s[5]]
    def string(blob, offset):
        end = blob.find(b'\0', offset)
        if end < 0: raise ValueError('Bad string offset')
        return blob[offset:end].decode('utf-8', 'surrogateescape')
    labels = [string(data(names), s[0]) for s in sections]
    alloc = {i for i,s in enumerate(sections) if s[2] & 2 and labels[i] != '.note.gnu.build-id'}
    if len({labels[i] for i in alloc}) != len(alloc): raise ValueError('Duplicate allocated section names')
    sec = {labels[i]: {'size':sections[i][5], 'type':sections[i][1], 'flags':sections[i][2], 'align':sections[i][8], 'sha256':digest(data(i))} for i in alloc}
    rel = {}
    for i,s in enumerate(sections):
        if s[1] not in (4,9) or s[7] not in alloc: continue
        if s[1] != 4 or s[9] != 24 or s[5]%24: raise ValueError('Expected AArch64 RELA')
        symsec = sections[s[6]]
        if symsec[1] != 2 or symsec[9] != 24 or symsec[5]%24: raise ValueError('Invalid symbol table')
        syms, strings = data(s[6]), data(symsec[6])
        rows = []
        for off,info,addend in struct.iter_unpack('<QQq', data(i)):
            index, kind = info >> 32, info & 0xffffffff
            name, stinfo, other, shndx, value, size = struct.unpack_from('<IBBHQQ', syms, index*24)
            if shndx == 0:
                target = ['undefined', string(strings, name)]
            elif shndx < n:
                # Local and section symbols can be reordered or renamed after stripping.
                target = ['defined', labels[shndx], value]
            else:
                target = ['special', shndx, value, string(strings, name)]
            rows.append([off, kind, target, addend])
        label = labels[s[7]]
        if label in rel: raise ValueError('Duplicate relocation target section')
        rel[label] = {'count':len(rows), 'sha256':digest(json.dumps(rows, separators=(',',':'), sort_keys=True).encode())}
    return {'sections':sec,'relocations':rel}

def compare_fingerprints(actual, expected):
    result = {}
    for key in ('sections','relocations'):
        a, b = actual[key], expected[key]
        result[key+'_differences'] = {k:{'reference':b.get(k),'built':a.get(k)} for k in sorted(a.keys()|b.keys()) if a.get(k)!=b.get(k)}
    result['match'] = not any(result.values())
    result['reference_relocation_count'] = sum(x['count'] for x in expected['relocations'].values())
    result['built_relocation_count'] = sum(x['count'] for x in actual['relocations'].values())
    return result

if __name__ == '__main__':
    print(json.dumps(fingerprint(sys.argv[1]), indent=2, sort_keys=True))
