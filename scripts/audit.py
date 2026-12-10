#!/usr/bin/env python3
import hashlib, json, pathlib, re, subprocess, sys, tarfile, io, tempfile
from elfcheck import fingerprint, compare_fingerprints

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
 return {'sha256':hashlib.sha256(p.read_bytes()).hexdigest(),'size':p.stat().st_size,'aarch64':bool(re.search(r'Machine:\s*AArch64',h) and re.search(r'Class:\s*ELF64',h) and re.search(r'Type:\s*REL',h)),'this_module_size':int(m.group(1),16),'vermagic':field('vermagic'),'name':field('name'),'depends':sorted(filter(None,field('depends').split(','))),'imports':imports,'fingerprint':fingerprint(p)}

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

def dependency_abi(pkg):
 m=re.search(r'\bkernel\s*\(\s*=\s*([^\s)]+)\s*\)',pkg.get('Depends',''))
 return m.group(1) if m else None

def mod_pass(x):
 return bool(x['module']['aarch64'] and x['vermagic_match'] and x['this_module_match'] and x['depends_match'] and not x['imports_absent_live'] and not x['imports_absent_exports'])

def control_pass(x):
 return bool(mod_pass(x) and not x['imports_added'] and not x['imports_removed'] and x['elf_comparison']['match'])

def path_match(pkg):
 return [x.removeprefix('./').lstrip('/') for x in pkg.get('files',[]) if x.endswith('/amneziawg.ko')]==['lib/modules/6.6.95/amneziawg.ko']

def main():
 mode, ref, kernel, out = sys.argv[1:5]; ref,kernel,out=map(pathlib.Path,(ref,kernel,out)); target=json.loads((ref/'target.json').read_text()); live=set((ref/'runtime-symbol-names.txt').read_text().splitlines()); exports={x.split()[1] for x in (kernel/'Module.symvers').read_text().splitlines() if len(x.split())>=2}
 live |= set().union(*(set(m['imports']) for m in target['modules'].values()))
 orig=config(ref/'kernel.config'); built=config(kernel/'.config'); keys=sorted(orig.keys()|built.keys()); diff={k:[orig.get(k),built.get(k)] for k in keys if orig.get(k,'n')!=built.get(k,'n')}
 metadata={'CONFIG_CC_VERSION_TEXT','CONFIG_BUILD_SALT','CONFIG_PAHOLE_VERSION'}
 meaningful={k:v for k,v in diff.items() if k not in metadata}
 abi=(kernel/'.vermagic').read_text().strip(); abi_match=abi==target['kernel_package'].split('~')[1].rsplit('-r',1)[0]
 def control(p,name):
  original=target['modules'][name]; m=module(p); result=compare(m,original,live,exports)
  result['elf_comparison']=compare_fingerprints(m['fingerprint'],original['fingerprint'])
  return result
 wg=control(kernel/'drivers/net/wireguard/wireguard.ko','wireguard')
 report={'target_abi':target['kernel_package'],'built_abi_hash':abi,'abi_match':abi_match,'config_differences':diff,'nonmetadata_config_differences':meaningful,'wireguard':wg,'runtime_symbol_warning':'Runtime evidence = kallsyms names plus known imports. Not proof of export visibility or ABI; Module.symvers belongs to the rebuilt kernel. ELF comparison covers allocated sections except build-id, plus their normalized relocations, not every kernel structure.','baseline_available':False,'prepare_control_gate':False,'prepare_gate':False,'static_gate':False}
 baseline=out/'baseline-amneziawg.ko'; baseline_control=out/'baseline-amneziawg.control.json'
 if baseline.is_file() and baseline_control.is_file():
  old=control(baseline,'amneziawg'); ctrl=json.loads(baseline_control.read_text())
  report.update(baseline_available=True,baseline_awg=old,baseline_package=ctrl,baseline_kernel_dependency=dependency_abi(ctrl),baseline_path_match=path_match(ctrl))
  report['baseline_version_match']=ctrl.get('Version')==target['reference_awg_package']
  report['baseline_abi_match']=dependency_abi(ctrl)==target['kernel_package']
  report['prepare_control_gate']=bool(not meaningful and control_pass(wg) and control_pass(old) and report['baseline_version_match'] and report['baseline_path_match'] and ctrl.get('Architecture')==target['architecture'] and old['module']['name']=='amneziawg' and wg['module']['name']=='wireguard')
  report['prepare_gate']=bool(report['prepare_control_gate'] and abi_match and report['baseline_abi_match'])
 (out/'audit.json').write_text(json.dumps(report,indent=2)+'\n')
 if mode=='build':
  report['packages']={p.name:ipk(p) for p in sorted((out/'candidate-ipk').glob('*.ipk'))}
  pkgs={v['Package']:v for v in report['packages'].values()}; required={'kmod-amneziawg','amneziawg-tools','luci-proto-amneziawg'}
  if len(pkgs)!=len(report['packages']) or not required<=pkgs.keys(): raise ValueError('Missing or duplicated candidate IPKs')
  new=pkgs['kmod-amneziawg']; n=compare(new['module'],target['modules']['amneziawg'],live,exports); report['new_awg']=n
  expected={'kmod-amneziawg':'6.6.95.3.1.20261113.02-r1','amneziawg-tools':'3.1.20260812-r1','luci-proto-amneziawg':'3.1.1-r2'}
  versions=all(pkgs[k]['Version']==v for k,v in expected.items()); report['versions_match']=versions
  report['ipk_kernel_dependency']=dependency_abi(new)
  report['ipk_target_dependency_match']=dependency_abi(new)==target['kernel_package']
  report['ipk_module_path_match']=path_match(new)
  report['ipk_tools_path_match']=any(x.removeprefix('./').lstrip('/')=='usr/bin/awg' for x in pkgs['amneziawg-tools']['files'])
  installed=dict(x.split(' - ',1) for x in (ref/'installed-packages.txt').read_text().splitlines()); known=set(installed)|set(pkgs)
  missing={k:[d.strip() for d in v.get('Depends','').split(',') if d.strip() and not any(re.split(r'\s*\(',a.strip())[0] in known for a in d.split('|'))] for k,v in pkgs.items()}
  report['missing_dependency_names']=missing
  report['dependency_warning']='Non-kernel dependencies checked by name only, not by version or virtual provides; review before install.'
  report['static_gate']=bool(report['prepare_gate'] and mod_pass(n) and n['module']['name']=='amneziawg' and versions and report['ipk_target_dependency_match'] and report['ipk_module_path_match'] and report['ipk_tools_path_match'] and not any(missing.values()) and all(v.get('Architecture') in ('all',target['architecture']) for v in pkgs.values()))
 (out/'audit.json').write_text(json.dumps(report,indent=2)+'\n'); print('ABI match:',abi_match,'config differences:',len(meaningful),'control gate:',report['prepare_control_gate'],'prepare gate:',report['prepare_gate'],'static gate:',report['static_gate'])
 if mode=='build' and not report['static_gate']: sys.exit(3)
if __name__=='__main__': main()
