#!/usr/bin/env python3
"""Report defconfig differences; fail before toolchain on missing explicit kernel selections."""
import json, pathlib, re, sys

def parse(path):
    out = {}
    for line in pathlib.Path(path).read_text().splitlines():
        m = re.fullmatch(r'(CONFIG_[^=\s]+)=(.*)', line)
        if m: out[m[1]] = m[2]; continue
        m = re.fullmatch(r'# (CONFIG_\S+) is not set', line)
        if m: out[m[1]] = 'n'
    return out

def compare_config(requested, resolved):
    diff = {k:{'requested':v,'resolved':resolved.get(k,'n')} for k,v in requested.items() if resolved.get(k,'n')!=v}
    kmods = {k:v for k,v in diff.items() if k.startswith('CONFIG_PACKAGE_kmod-') and v['requested'] in ('y','m')}
    kernel = {k:v for k,v in diff.items() if k.startswith('CONFIG_KERNEL_')}
    required = ('CONFIG_TARGET_mediatek','CONFIG_TARGET_mediatek_filogic','CONFIG_TARGET_mediatek_filogic_DEVICE_glinet_gl-mt6000','CONFIG_PACKAGE_kmod-wireguard','CONFIG_PACKAGE_kmod-amneziawg','CONFIG_PACKAGE_amneziawg-tools','CONFIG_PACKAGE_luci-proto-amneziawg','CONFIG_PACKAGE_ndisc6','CONFIG_PACKAGE_rdisc6')
    missing = [k for k in required if resolved.get(k) != 'y']
    return {'explicit_differences':diff,'changed_requested_kmods':kmods,'changed_kernel_options':kernel,'missing_required':missing,'preflight_pass':not(kmods or kernel or missing)}

if __name__ == '__main__':
    requested, resolved, output = sys.argv[1:4]
    result=compare_config(parse(requested),parse(resolved))
    pathlib.Path(output).write_text(json.dumps(result,indent=2)+'\n')
    print('Original configuration preflight:', result['preflight_pass'], 'explicit changes:',len(result['explicit_differences']))
    if not result['preflight_pass']: sys.exit(2)
