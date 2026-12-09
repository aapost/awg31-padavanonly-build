#!/usr/bin/env python3
import hashlib, json, pathlib, re, subprocess, sys, tarfile, io, tempfile

def run(*a): return subprocess.check_output(a,text=True)
def config(p):
 d={}
 for l in p.read_text().splitlines():
  m=re.fullmatch(r'(CONFIG_\w+)=(.*)',l)
  if m: d[m[1]]=m[2]; continue
  m=re.fullmatch(r'# (CONFIG_\w+) is not set',l)
  if m: d[m[1]]='n'
 return d

def module(p):
 h=run('readelf','-h',str(p)); sec=run('readelf','-SW',str(p)); info=run('readelf','-p','.modinfo',str(p)); syms=run('readelf','-Ws',str(p))
 def field(n):
  m=re.search(r'\b'+n+r'=(.*)',info); return m.group(1).strip() if m else ''
 m=re.search(r'\.gnu\.linkonce\.this_module\s+\S+\s+\S+\s+\S+\s+([0-9a-f]+)',sec)
 if not m: raise ValueError(f'No this_module in {p}')
 imports=sorted({x.split()[7] for x in syms.splitlines() if len(x.split())>=8 and x.split()[6]=='UND'})
 return {'sha256':hashlib.sha256(p.read_bytes()).hexdigest(),'size':p.stat().st_size,'aarch64':bool(re.search(r'Machine:\s*AArch64',h) and re.search(r'Class:\s*ELF64',h) and re.search(r'Type:\s*REL',h)),'this_module_size':int(m.group(1),16),'vermagic':field('vermagic'),'name':field('name'),'depends':sorted(filter(None,field('depends').split(','))),'imports':imports}

def archive_members(blob):
 if blob.startswith(b'!<arch>\n'):
  d={}; i=8
  while i+60<=len(blob):
   hdr=blob[i:i+60]; n=int(hdr[48:58]); name=hdr[:16].decode().strip().rstrip('/'); i+=60
   if hdr[58:60]!=b'`\n' or i+n>len(blob): raise ValueError('Bad ar')
   d[name]=blob[i:i+n]; i+=n+(n%2)
  return d
 with tarfile.open(fileobj=io.BytesIO(blob),mode='r:*') as t:
  return {pathlib.PurePosixPath(m.name).name:t.extractfile(m).read() for m in t if m.isfile()}

def ipk(p):
 m=archive_members(p.read_bytes()); c=[v for k,v in m.items() if k.startswith('control.tar')]; d=[v for k,v in m.items() if k.startswith('data.tar')]
 if len(c)!=1 or len(d)!=1: raise ValueError(f'Invalid IPK {p}')
 ctrl=archive_members(c[0])['control'].decode(); fields=dict(re.findall(r'^([\w-]+):\s*(.*)$',ctrl,re.M))
 with tarfile.open(fileobj=io.BytesIO(d[0]),mode='r:*') as t:
  files=[x.name for x in t if x.isfile()]; kos=[x for x in files if x.endswith('/amneziawg.ko')]
  if fields.get('Package')=='kmod-amneziawg':
   if len(kos)!=1: raise ValueError('Expected exactly one amneziawg.ko')
   with tempfile.TemporaryDirectory() as td:
    ko=pathlib.Path(td)/'amneziawg.ko'; ko.write_bytes(t.extractfile(kos[0]).read()); fields['module']=module(ko)
  fields['files']=files
 return fields

def compare(mod, original, live, exports):
 return {'module':mod,'vermagic_match':mod['vermagic']==original['vermagic'],'this_module_match':mod['this_module_size']==original['this_module_size'],'depends_match':sorted(original['depends'])==mod['depends'],'imports_added':sorted(set(mod['imports'])-set(original['imports'])),'imports_removed':sorted(set(original['imports'])-set(mod['imports'])),'imports_absent_live':sorted(set(mod['imports'])-live),'imports_absent_exports':sorted(set(mod['imports'])-exports),'hash_match':mod['sha256']==original['sha256']}

def main():
 mode, ref, kernel, out = sys.argv[1:5]; ref,kernel,out=map(pathlib.Path,(ref,kernel,out)); target=json.loads((ref/'target.json').read_text()); live=set((ref/'runtime-symbol-names.txt').read_text().splitlines()); exports={x.split()[1] for x in (kernel/'Module.symvers').read_text().splitlines() if len(x.split())>=2}
 # CONFIG_KALLSYMS_ALL is off: some known imports (especially data) are not listed.
 live |= set().union(*(set(m['imports']) for m in target['modules'].values()))
 orig=config(ref/'kernel.config'); built=config(kernel/'.config'); keys=sorted(orig.keys()|built.keys()); diff={k:[orig.get(k),built.get(k)] for k in keys if orig.get(k,'n')!=built.get(k,'n')}
 # Report every difference; exclude only metadata values from the conservative gate.
 metadata={'CONFIG_CC_VERSION_TEXT','CONFIG_BUILD_SALT','CONFIG_PAHOLE_VERSION'}
 meaningful={k:v for k,v in diff.items() if k not in metadata}
 abi=(kernel/'.vermagic').read_text().strip(); abi_match=abi==target['kernel_package'].split('~')[1].rsplit('-r',1)[0]
 wg=compare(module(kernel/'drivers/net/wireguard/wireguard.ko'),target['modules']['wireguard'],live,exports)
 report={'target_abi':target['kernel_package'],'built_abi_hash':abi,'abi_match':abi_match,'config_differences':diff,'nonmetadata_config_differences':meaningful,'wireguard':wg,'runtime_symbol_warning':'Runtime evidence = kallsyms names plus imports of the two already-loaded original modules (KALLSYMS_ALL is off). This is not proof of export visibility or ABI; Module.symvers is only for the rebuilt kernel.'}
 def mod_pass(x): return x['module']['aarch64'] and x['vermagic_match'] and x['this_module_match'] and x['depends_match'] and not x['imports_absent_live'] and not x['imports_absent_exports']
 if mode=='build':
  old=compare(module(out/'baseline-amneziawg.ko'),target['modules']['amneziawg'],live,exports)
  report['baseline_awg']=old; report['packages']={}
  for p in sorted((out/'candidate-ipk').glob('*.ipk')): report['packages'][p.name]=ipk(p)
  pkgs={v['Package']:v for v in report['packages'].values()}; required={'kmod-amneziawg','amneziawg-tools','luci-proto-amneziawg'}
  if not required<=pkgs.keys(): raise ValueError('Missing candidate IPKs')
  new=pkgs['kmod-amneziawg']; n=compare(new['module'],target['modules']['amneziawg'],live,exports); report['new_awg']=n
  expected={'kmod-amneziawg':'6.6.95.3.1.20261113.02-r1','amneziawg-tools':'3.1.20260812-r1','luci-proto-amneziawg':'3.1.1-r2'}
  versions=all(pkgs[k]['Version']==v for k,v in expected.items()); report['versions_match']=versions
  kernel_dep=re.search(r'\bkernel\s*\(\s*=\s*([^\s)]+)\s*\)',new.get('Depends',''))
  report['ipk_kernel_dependency']=kernel_dep.group(1) if kernel_dep else None
  report['ipk_target_dependency_match']=bool(kernel_dep and kernel_dep.group(1)==target['kernel_package'])
  # Name-level dependency review, not a version solver. Do not ignore unresolved alternatives.
  installed=dict(x.split(' - ',1) for x in (ref/'installed-packages.txt').read_text().splitlines()); known=set(installed)|set(pkgs)
  missing={k:[d.strip() for d in v.get('Depends','').split(',') if d.strip() and not any(re.split(r'\s*\(',a.strip())[0] in known for a in d.split('|'))] for k,v in pkgs.items()}
  report['missing_dependency_names']=missing
  report['static_gate']=bool(abi_match and not meaningful and mod_pass(wg) and not wg['imports_added'] and not wg['imports_removed'] and mod_pass(old) and not old['imports_added'] and not old['imports_removed'] and mod_pass(n) and versions and report['ipk_target_dependency_match'] and not any(missing.values()) and all(v.get('Architecture') in ('all',target['architecture']) for v in pkgs.values()))
 else: report['static_gate']=False
 (out/'audit.json').write_text(json.dumps(report,indent=2)+'\n'); print('ABI match:',abi_match,'config differences:',len(meaningful),'static gate:',report['static_gate'])
 # Even a passing gate is not proof of compatibility; all IPKs require human review.
 if mode=='build' and not report['static_gate']: sys.exit(3)
if __name__=='__main__': main()
