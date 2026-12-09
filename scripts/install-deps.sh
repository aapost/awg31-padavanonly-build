#!/usr/bin/env bash
set -euo pipefail
sudo apt-get update
sudo apt-get install -y build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext git libncurses-dev libssl-dev python3 python3-setuptools python3-dev rsync unzip zlib1g-dev file wget curl ca-certificates ccache cmake device-tree-compiler ecj fastjar libelf-dev libglib2.0-dev libgmp3-dev libmpc-dev libreadline-dev libtool libyaml-dev lld llvm lrzsz ninja-build patch pkgconf python3-ply python3-docutils qemu-utils re2c scons squashfs-tools swig texinfo xsltproc xxd zstd libzstd-dev autoconf automake autopoint gperf help2man intltool bzip2 cpio subversion u-boot-tools dwarves binutils
