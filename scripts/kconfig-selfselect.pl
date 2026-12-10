#!/usr/bin/env perl
# Keep the original metadata generator for every command. Filter only the two
# tautological Kconfig selects and self-referencing select conditions.
# A select already applies max(target, source) to a tristate target.
use strict;
use warnings;
use FindBin qw($Bin);
my $original = "$Bin/package-metadata.awg-original.pl";
my ($command) = grep { $_ !~ /^-/ } @ARGV;
if (!defined($command) || $command ne 'config') {
    exec $^X, $original, @ARGV or die "exec original metadata: $!";
}
open my $pipe, '-|', $^X, $original, @ARGV or die "start original metadata: $!";
my $symbol = '';
my %removed;
while (my $line = <$pipe>) {
    if ($line =~ /^\s*(?:config|menuconfig)\s+(\S+)/) { $symbol = $1; }
    elsif ($line =~ /^\s*(?:menu|endmenu|choice|endchoice|if|endif|comment|source|rsource|osource|orsource)\b/) { $symbol = ''; }
    if ($symbol =~ /^PACKAGE_(?:ndisc6|rdisc6)$/ && $line =~ /^\s*select\s+\Q$symbol\E(?:\s+if\s+[^\r\n]+)?\s*$/) {
        $removed{$symbol}++;
        if (defined $ENV{AWG_KCONFIG_FIX_LOG}) {
            open my $log, '>>', $ENV{AWG_KCONFIG_FIX_LOG} or die "open Kconfig log: $!";
            print {$log} "Removed self-select in $symbol: $line";
            close $log or die "close Kconfig log: $!";
        }
        next;
    }
    # Exact expressions from v0.5.1 generated Kconfig. The condition
    # target < source is redundant and creates a recursive dependency.
    if ($symbol =~ /^PACKAGE_(?:luci-app-modem|qmodem)$/ &&
        $line =~ /^(\s*select\s+)(PACKAGE_(?:ndisc6|rdisc6))\s+if\s+\2\s*<\s*\Q$symbol\E[ \t]*(\r?\n)?$/) {
        my $replacement = "$1$2" . ($3 // '');
        if (defined $ENV{AWG_KCONFIG_FIX_LOG}) {
            open my $log, '>>', $ENV{AWG_KCONFIG_FIX_LOG} or die "open Kconfig log: $!";
            print {$log} "Simplified conditional select in $symbol: $line";
            close $log or die "close Kconfig log: $!";
        }
        $line = $replacement;
    }
    print $line or die "write metadata: $!";
}
close $pipe or die "original metadata generator failed: $?";
