#!/usr/bin/env python3
import hashlib, importlib.util, io, json, pathlib, re, struct, subprocess, sys, tarfile, tempfile
from audit import ipk, path_match, module, dependency_abi
from elfcheck import fingerprint, compare_fingerprints
ROOT=pathlib.Path(__file__).resolve().parents[1]

def load(name,file):
    s=importlib.util.spec_from_file_location(name,ROOT/'scripts'/file); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); return m
cfg=load('origcfg','original-config.py'); collect=load('collect','collect-ipk.py')
ref=ROOT/'reference'; t=json.loads((ref/'target.json').read_text())
assert t['reference_awg']=='1.0.20251005'
assert t['source_revision_full']=='2806544a5a38283c6e778fa0a91e955e27e9987e'
feeds=[line.split() for line in (ref/'build.feeds').read_text().splitlines()]
assert len(feeds)==6 and {x[1] for x in feeds}=={'packages','luci','routing','telephony','qmodem','awgopenwrt'}
assert all(re.fullmatch(r'https://github\.com/[\w.-]+/[\w.-]+\.git\^[0-9a-f]{40}',x[2]) for x in feeds)
assert sum(x['count'] for x in t['modules']['wireguard']['fingerprint']['relocations'].values())==1318
orig=cfg.parse(ref/'build.config'); assert cfg.compare_config(orig,orig)['preflight_pass']
for key in ('CONFIG_PACKAGE_kmod-crypto-acompress','CONFIG_KERNEL_DEVMEM','CONFIG_PACKAGE_kmod-amneziawg','CONFIG_PACKAGE_ndisc6','CONFIG_PACKAGE_rdisc6'):
    changed={**orig,key:'n'}; assert not cfg.compare_config(orig,changed)['preflight_pass']
# Construct a little-endian AArch64 ET_REL fixture with allocated code, a canonical
# relocation to an undefined symbol, debug data, modinfo and a module structure.
def elf(path, code=b'\x00\x00\x00\x94', addend=0, debug=b'debug'):
    names=['','.text','.rela.text','.symtab','.strtab','.shstrtab','.bss','.debug_info','.modinfo','.gnu.linkonce.this_module']
    shnames=b''; offsets=[]
    for name in names: offsets.append(len(shnames)); shnames+=name.encode()+b'\0'
    strtab=b'\0kernel_export\0'; symtab=b'\0'*24+struct.pack('<IBBHQQ',1,0x10,0,0,0,0)
    blobs=[b'',code,struct.pack('<QQq',0,(1<<32)|283,addend),symtab,strtab,shnames,b'',debug,b'name=amneziawg\0vermagic=6.6.95 SMP mod_unload aarch64\0depends=\0',b'\0'*704]
    attrs=[(0,0,0,0,0,0),(1,6,0,0,4,0),(4,64,3,1,8,24),(2,0,4,1,8,24),(3,0,0,0,1,0),(3,0,0,0,1,0),(8,3,0,0,8,0),(1,0,0,0,1,0),(1,2,0,0,1,0),(1,3,0,0,64,0)]
    raw=bytearray(64); sections=[]
    for i,(blob,a) in enumerate(zip(blobs,attrs)):
        ty,flags,link,info,align,ent=a; pos=len(raw)
        if align:
            raw.extend(b'\0'*((-pos)%align)); pos=len(raw)
        size=16 if i==6 else len(blob)
        sections.append(struct.pack('<IIQQQQIIQQ',offsets[i],ty,flags,0,pos,size,link,info,align,ent)); raw.extend(blob)
    raw.extend(b'\0'*((-len(raw))%8)); off=len(raw); raw.extend(b''.join(sections))
    struct.pack_into('<16sHHIQQQIHHHHHH',raw,0,b'\x7fELF\x02\x01\x01'+b'\0'*9,1,183,1,0,0,off,0,64,0,0,64,len(names),5)
    path.write_bytes(raw)
def tar(items):
    b=io.BytesIO()
    with tarfile.open(fileobj=b,mode='w:gz') as f:
        for name,data in items.items():
            x=tarfile.TarInfo(name); x.size=len(data); f.addfile(x,io.BytesIO(data))
    return b.getvalue()
def mk_ipk(p,pkg,version,files,dep='libc'):
    ctrl=f'Package: {pkg}\nVersion: {version}\nArchitecture: aarch64_cortex-a53\nDepends: {dep}\n'.encode()
    p.write_bytes(tar({'control.tar.gz':tar({'./control':ctrl}),'data.tar.gz':tar(files)}))
with tempfile.TemporaryDirectory() as td:
    d=pathlib.Path(td); a,b=d/'a.ko',d/'b.ko'; elf(a); elf(b,debug=b'other')
    f=fingerprint(a); assert compare_fingerprints(fingerprint(b),f)['match']
    elf(b,code=b'\x01\x00\x00\x94'); assert not compare_fingerprints(fingerprint(b),f)['match']
    elf(b,addend=8); result=compare_fingerprints(fingerprint(b),f); assert result['relocations_differences'] and not result['sections_differences']
    assert module(a)['this_module_size']==704
    old=d/f'kmod-amneziawg_{collect.BASELINE}_aarch64_cortex-a53.ipk'
    dep=f'kernel (={t["kernel_package"]})'; mk_ipk(old,'kmod-amneziawg',collect.BASELINE,{'./lib/modules/6.6.95/amneziawg.ko':a.read_bytes()},dep)
    assert collect.extract_ko(old)==a.read_bytes(); assert path_match(ipk(old)) and dependency_abi(ipk(old))==t['kernel_package']
    new=d/f'kmod-amneziawg_{collect.VERSIONS["kmod-amneziawg"]}_aarch64_cortex-a53.ipk'; mk_ipk(new,'kmod-amneziawg',collect.VERSIONS['kmod-amneziawg'],{'./lib/modules/6.6.95/amneziawg.ko':a.read_bytes()},dep)
    assert collect.select(d,'kmod-amneziawg',collect.VERSIONS['kmod-amneziawg'])[0]==new
    wrong=d/'wrong.ipk'; mk_ipk(wrong,'kmod-amneziawg',collect.BASELINE,{'./lib/modules/6.6.104/amneziawg.ko':a.read_bytes()},dep); assert not path_match(ipk(wrong))
    assert collect.select(d,'luci-i18n-amneziawg-ru',None,optional=True) is None
    # Verify all 6 locked feeds on local git objects; a wrong SHA must fail.
    lock=d/'feeds.lock'; lines=[]; output=d/'out'; output.mkdir()
    for _,name,spec in feeds:
        p=d/'feeds'/name; p.mkdir(parents=True)
        subprocess.run(['git','init','-q',str(p)],check=True)
        subprocess.run(['git','-C',str(p),'-c','user.name=Fixture','-c','user.email=fixture@example.invalid','commit','--allow-empty','-qm','fixture'],check=True)
        url=spec.split('^')[0]; subprocess.run(['git','-C',str(p),'remote','add','origin',url],check=True)
        sha=subprocess.check_output(['git','-C',str(p),'rev-parse','HEAD'],text=True).strip(); lines.append(f'src-git {name} {url}^{sha}')
    lock.write_text('\n'.join(lines)+'\n'); cmd=['bash',str(ROOT/'scripts/locked-feeds.sh'),str(lock),str(output),'verify']; subprocess.run(cmd,cwd=d,check=True,stdout=subprocess.DEVNULL)
    lock.write_text('\n'.join(lines[:-1]+[lines[-1].split('^')[0]+'^'+'0'*40])+'\n'); assert subprocess.run(cmd,cwd=d,stdout=subprocess.DEVNULL).returncode!=0
print('PASS: original configuration gate, six exact feed locks, allocated ELF sections and relocations, baseline/candidate IPK selection and wrong kernel path rejection')
