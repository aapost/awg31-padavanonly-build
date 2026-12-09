#!/usr/bin/env python3
import pathlib, re, sys, json
ref, info, out = map(pathlib.Path, sys.argv[1:4])
installed = dict(x.split(' - ',1) for x in (ref/'installed-packages.txt').read_text().splitlines())
recipes = set(re.findall(r'^Package:\s*(\S+)', info.read_text(), re.M))
required = {'kmod-wireguard','kmod-amneziawg','amneziawg-tools','luci-proto-amneziawg'}
if required-recipes: raise SystemExit(f'Missing required recipes: {required-recipes}')
# Reconstruct package selection relevant to kernel; never build whole original package set.
kmods = {x for x in installed if x.startswith('kmod-')}
selected = (kmods & recipes) | required
# Keep the original kernel feature set as closely as available recipes allow.
# Full target selection, not another router's defconfig.
lines = ['CONFIG_TARGET_mediatek=y','CONFIG_TARGET_mediatek_filogic=y',
         'CONFIG_TARGET_MULTI_PROFILE=y','CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_glinet_gl-mt6000=y',
         'CONFIG_TARGET_DEVICE_PACKAGES_mediatek_filogic_DEVICE_glinet_gl-mt6000=""',
         'CONFIG_TARGET_PER_DEVICE_ROOTFS=y',
         'CONFIG_DEVEL=y','CONFIG_KERNEL_BUILD_DOMAIN="buildhost"',
         'CONFIG_KERNEL_BUILD_USER="builder"']
lines += [f'CONFIG_PACKAGE_{p}=m' for p in sorted(selected)]
if 'luci-i18n-amneziawg-ru' in recipes: lines.append('CONFIG_PACKAGE_luci-i18n-amneziawg-ru=m')
(out/'requested.config').write_text('\n'.join(lines)+'\n')
(out/'package-selection.json').write_text(json.dumps({'selected':sorted(selected),'missing_original_kmods':sorted(kmods-recipes)},indent=2)+'\n')
