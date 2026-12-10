#!/usr/bin/env perl
# Keep the original metadata generator for every command. Filter only the two
# tautological Kconfig selects observed in the v0.5 discover log.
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
    print $line or die "write metadata: $!";
}
close $pipe or die "original metadata generator failed: $?";
