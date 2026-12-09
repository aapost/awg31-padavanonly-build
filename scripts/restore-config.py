#!/usr/bin/env python3
# Optional experimental mode. Restore the exact live config BEFORE OpenWrt computes its own ABI.
import pathlib, sys, shutil
root, ref = map(pathlib.Path,sys.argv[1:3]); f=root/'include/kernel-defaults.mk'
s=f.read_text(); anchor='\t$(call Kernel/SetNoInitramfs)\n'
if s.count(anchor)!=1: raise SystemExit('Unknown kernel configure layout; refusing automatic edit')
shutil.copyfile(ref,root/'awg-reference.kernel.config')
s=s.replace(anchor,anchor+'\tcp $(LINUX_DIR)/.config.set $(LINUX_DIR)/.config.native-before-reference\n\tcp $(TOPDIR)/awg-reference.kernel.config $(LINUX_DIR)/.config.set\n')
f.write_text(s)
