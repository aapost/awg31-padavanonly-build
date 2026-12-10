#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp "$HERE/kconfig-selfselect.pl" "$T/package-metadata.pl"
cat > "$T/package-metadata.awg-original.pl" <<'PL'
use strict;
use warnings;
if (grep { $_ eq 'fail' } @ARGV) { exit 7; }
if (!grep { $_ eq 'config' } @ARGV) { print "other command\n"; exit 0; }
print <<'CONFIG';
menu "Network"
 config PACKAGE_ndisc6
  tristate "ndisc6"
  select PACKAGE_ndisc6
  select PACKAGE_rdisc6
  select PACKAGE_libc
 config PACKAGE_rdisc6
  select PACKAGE_rdisc6 if IPV6
  select PACKAGE_libc
 config PACKAGE_other
  select PACKAGE_ndisc6
  select PACKAGE_other
endmenu
CONFIG
PL
export AWG_KCONFIG_FIX_LOG="$T/log"
perl "$T/package-metadata.pl" config > "$T/out"
[[ $(grep -c 'Removed self-select' "$T/log") == 2 ]]
[[ $(grep -c '^  select PACKAGE_ndisc6$' "$T/out") == 1 ]]
[[ $(grep -c '^  select PACKAGE_rdisc6$' "$T/out") == 1 ]]
! grep -q 'select PACKAGE_rdisc6 if IPV6' "$T/out"
[[ $(grep -c '^  select PACKAGE_libc$' "$T/out") == 2 ]]
grep -q '^  select PACKAGE_other$' "$T/out"
[[ $(perl "$T/package-metadata.pl" mk) == 'other command' ]]
if perl "$T/package-metadata.pl" config fail > /dev/null 2>&1; then exit 1; fi
printf 'PASS: only ndisc6/rdisc6 self-selects removed; other selections and generator failure preserved\n'
