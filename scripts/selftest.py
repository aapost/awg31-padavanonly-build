#!/usr/bin/env python3
import io, json, pathlib, re, subprocess, sys, tarfile, tempfile, hashlib
from audit import config, archive_members, ipk, compare
ROOT=pathlib.Path(__file__).resolve().parents[1]
ref=ROOT/'reference'; t=json.loads((ref/'target.json').read_text())
assert t['kernel_package']=='6.6.95~3ca4b8cb2fcc3a2027e8496143a86cab-r1'
assert t['modules']['amneziawg']['this_module_size']==704
assert t['modules']['wireguard']['this_module_size']==704
assert t['live_config_ym_md5']==hashlib.md5(('\n'.join(sorted(x for x in (ref/'kernel.config').read_text().splitlines() if re.search(r'=[ym]$',x)))+'\n').encode()).hexdigest()
assert config(ref/'kernel.config')['CONFIG_MODVERSIONS']=='n'
assert config(ref/'kernel.config')['CONFIG_WIREGUARD']=='m'
assert t['live_config_ym_md5'] != t['kernel_package'].split('~')[1].rsplit('-r',1)[0]
assert not re.search(r'^[0-9a-f]{16}\s', (ref/'runtime-symbol-names.txt').read_text(),re.M)
def tar(items):
 b=io.BytesIO()
 with tarfile.open(fileobj=b,mode='w:gz') as f:
  for name,data in items.items():
   x=tarfile.TarInfo(name); x.size=len(data); f.addfile(x,io.BytesIO(data))
 return b.getvalue()
with tempfile.TemporaryDirectory() as d:
 d=pathlib.Path(d); p=d/'tools.ipk'; p.write_bytes(tar({'control.tar.gz':tar({'./control':b'Package: amneziawg-tools\nVersion: 3.1.20260812-r1\nArchitecture: aarch64_cortex-a53\nDepends: libc\n'}),'data.tar.gz':tar({'./usr/bin/awg':b'x'})}))
 assert ipk(p)['Package']=='amneziawg-tools'
 assert ipk(p)['files']==['./usr/bin/awg']
 info=d/'packageinfo'; info.write_text(''.join(f'Package: {x}\n' for x in ['kmod-wireguard','kmod-amneziawg','amneziawg-tools','luci-proto-amneziawg']))
 subprocess.run([sys.executable,str(ROOT/'scripts/configure.py'),str(ref),str(info),str(d)],check=True)
 assert 'CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_glinet_gl-mt6000=y' in (d/'requested.config').read_text()
 # Verify reference override is anchored and does not write .vermagic.
 (d/'include').mkdir(); f=d/'include/kernel-defaults.mk'; f.write_text('define Kernel/Configure/Default\n\t$(call Kernel/SetNoInitramfs)\n\tgrep test > $(LINUX_DIR)/.vermagic\nendef\n')
 subprocess.run([sys.executable,str(ROOT/'scripts/restore-config.py'),str(d),str(ref/'kernel.config')],check=True)
 assert f.read_text().count('.vermagic')==1
 assert 'awg-reference.kernel.config $(LINUX_DIR)/.config.set' in f.read_text()
 # Missing anchor must reject the patch.
 f.write_text('unrecognized\n'); assert subprocess.run([sys.executable,str(ROOT/'scripts/restore-config.py'),str(d),str(ref/'kernel.config')],capture_output=True).returncode!=0
 m={'vermagic':'6.6.95 SMP mod_unload aarch64','this_module_size':704,'depends':['x'],'imports':['a','b'],'sha256':'one'}
 old={**m,'imports':['a'],'sha256':'two'}; c=compare(m,old,{'a'},{'a','b'})
 assert c['imports_added']==['b'] and c['imports_absent_live']==['b'] and not c['hash_match']
print('PASS: reference data, IPK parser, configuration generation, restore hook, ABI/ELF comparison fixtures')
