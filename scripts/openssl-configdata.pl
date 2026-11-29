#!/usr/bin/env perl
# Prints, as JSON, what OpenSSL's Configure computed for one configured build folder:
# the source files of the libraries, the per-library preprocessor definitions and
# include folders, and the files the build generates. Used by vendor.py.
#
# Usage: openssl-configdata.pl <build folder> <library>...
#
# Paths are reported relative to the source tree ("src") or the build folder ("gen"),
# so that nothing of the machine that ran Configure appears in the output.

use strict;
use warnings;
use Cwd qw(abs_path);
use File::Spec;
use JSON::PP;
no warnings "once";

my ($build, @libraries) = @ARGV;
die "usage: $0 <build folder> <library>...\n" unless $build && @libraries;
$build = abs_path($build);
chdir $build or die "cannot enter $build: $!\n";
unshift @INC, $build;
require configdata;

our (%config, %unified_info);
*config = \%configdata::config;
*unified_info = \%configdata::unified_info;

my $source = abs_path($config{sourcedir});

# Classifies a path from configdata.pm (relative to the build folder).
sub classify {
    my ($path) = @_;
    my $absolute = File::Spec->rel2abs($path, $build);
    $absolute = File::Spec->canonpath($absolute);
    1 while $absolute =~ s{/[^/]+/\.\.(/|$)}{$1};
    if (index($absolute, "$source/") == 0 || $absolute eq $source) {
        return { tree => "src", path => File::Spec->abs2rel($absolute, $source) };
    }
    if (index($absolute, "$build/") == 0 || $absolute eq $build) {
        return { tree => "gen", path => File::Spec->abs2rel($absolute, $build) };
    }
    die "path outside the source and build folders: $path\n";
}

my %result = (libraries => {}, generate => {});
for my $library (@libraries) {
    die "unknown library $library\n" unless $unified_info{sources}{$library};
    my @sources;
    my %objects_seen;
    my @pending = @{$unified_info{sources}{$library}};
    while (@pending) {
        my $item = shift @pending;
        if ($item =~ /\.a$/) {
            # A static library folded into this one; it must be one of the listed libraries.
            die "$library includes $item, which is not listed\n" unless grep { $_ eq $item } @libraries;
            next;
        } elsif ($item =~ /\.o$/) {
            next if $objects_seen{$item}++;
            die "object $item has its own defines\n" if @{$unified_info{defines}{$item} // []};
            push @pending, @{$unified_info{sources}{$item} // []};
        } else {
            push @sources, classify($item);
        }
    }
    my %includes;
    for my $object (keys %objects_seen, $library) {
        for my $folder (@{$unified_info{includes}{$object} // []}) {
            my $c = classify($folder);
            $includes{"$c->{tree}\0$c->{path}"} = 1;
        }
    }
    $result{libraries}{$library} = {
        sources  => [ sort { $a->{tree} cmp $b->{tree} || $a->{path} cmp $b->{path} } @sources ],
        defines  => [ @{$unified_info{defines}{$library} // []} ],
        includes => [ map { my ($t, $p) = split /\0/; { tree => $t, path => $p } } sort keys %includes ],
    };
}

for my $file (sort keys %{$unified_info{generate}}) {
    my ($generator) = @{$unified_info{generate}{$file}};
    next unless defined $generator;
    $result{generate}{$file} = classify($generator)->{path};
}

print JSON::PP->new->canonical->pretty->encode(\%result);
