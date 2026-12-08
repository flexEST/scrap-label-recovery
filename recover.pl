#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
use Getopt::Long;

sub ident {
    my ($value, $field) = @_;
    die "$field: expected identifier\n" if !defined($value) || ref($value)
        || $value !~ /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/;
    return "$value";
}

sub grams {
    my ($value, $field) = @_;
    die "$field: expected integer grams from 0 through 1000000\n"
        if !defined($value) || ref($value) || $value !~ /\A[0-9]{1,7}\z/ || $value > 1_000_000;
    return 0 + $value;
}

sub rows {
    my ($data, $key, $max) = @_;
    my $rows = $data->{$key};
    die "$key: expected array of at most $max objects\n"
        if ref($rows) ne 'ARRAY' || @$rows > $max || grep { ref($_) ne 'HASH' } @$rows;
    return @$rows;
}

sub augment {
    my ($o, $eligible, $owners, $seen, $reserved) = @_;
    for my $s (@{ $eligible->{$o} }) {
        next if defined($reserved) && $s eq $reserved;
        next if $seen->{$s}++;
        if (!exists($owners->{$s}) || augment($owners->{$s}, $eligible, $owners, $seen, $reserved)) {
            $owners->{$s} = $o;
            return 1;
        }
    }
    return 0;
}

sub feasible {
    my ($ids, $eligible, $fixed_obs, $fixed_spool) = @_;
    my %owners;
    for my $o (@$ids) {
        next if defined($fixed_obs) && $o eq $fixed_obs;
        return 0 unless augment($o, $eligible, \%owners, {}, $fixed_spool);
    }
    return 1;
}

sub recover {
    my ($data) = @_;
    die "expected a JSON object\n" if ref($data) ne 'HASH';
    my $tol = grams($data->{tolerance_g} // 3, 'tolerance_g');
    my (%spools, %usage, %used, %eligible, %reverse, %seen_obs);
    for my $r (rows($data, 'spools', 24)) {
        my $id = ident($r->{id}, 'spool id');
        die "duplicate spool $id\n" if exists $spools{$id};
        my $net = grams($r->{opening_net_g}, "opening_net_g for $id");
        my $tare = grams($r->{tare_g}, "tare_g for $id");
        $spools{$id} = {material => ident($r->{material}, "material for $id"), net => $net, tare => $tare};
    }

    my $replays = 0;
    for my $r (rows($data, 'usage', 5000)) {
        my $event = ident($r->{event_id}, 'event_id');
        my $spool = ident($r->{spool_id}, "spool_id for $event");
        die "unknown spool $spool in $event\n" unless exists $spools{$spool};
        my $used = grams($r->{used_g}, "used_g for $event");
        my $row = "$spool:$used";
        if (exists $usage{$event}) {
            die "conflicting replay of $event\n" if $usage{$event} ne $row;
            ++$replays;
            next;
        }
        $usage{$event} = $row;
        $used{$spool} += $used;
    }

    my (%remaining, %gross);
    my @excluded;
    for my $id (sort keys %spools) {
        $remaining{$id} = $spools{$id}{net} - ($used{$id} // 0);
        die "recorded use exceeds opening weight for $id\n" if $remaining{$id} < 0;
        if ($remaining{$id} == 0) {
            push @excluded, $id;
        } else {
            $gross{$id} = $remaining{$id} + $spools{$id}{tare};
        }
    }

    for my $r (rows($data, 'observations', 24)) {
        my $id = ident($r->{id}, 'observation id');
        die "duplicate observation $id\n" if $seen_obs{$id}++;
        my $weight = grams($r->{gross_g}, "gross_g for $id");
        my $material = exists $r->{material} ? ident($r->{material}, "material for $id") : undef;
        my @possible = grep {
            (!defined($material) || $spools{$_}{material} eq $material)
                && abs($weight - $gross{$_}) <= $tol
        } sort keys %gross;
        $eligible{$id} = \@possible;
        push @{ $reverse{$_} }, $id for @possible;
    }

    my (%results, %visited);
    for my $first (sort keys %eligible) {
        next if $visited{$first}++;
        my @todo = ($first);
        my (%shared, @ids);
        while (@todo) {
            my $id = shift @todo;
            push @ids, $id;
            for my $s (@{ $eligible{$id} }) {
                next if $shared{$s}++;
                push @todo, grep { !$visited{$_}++ } @{ $reverse{$s} };
            }
        }

        my $feasible = feasible(\@ids, \%eligible);
        for my $id (sort @ids) {
            my $r = $results{$id} = { id => $id, candidates => $eligible{$id} };
            if (!@{ $eligible{$id} }) {
                $r->{status} = 'no_match';
                next;
            }
            if (!$feasible) {
                $r->{status} = 'contention';
                next;
            }
            my @options = grep { feasible(\@ids, \%eligible, $id, $_) } @{ $eligible{$id} };
            $r->{feasible_candidates} = \@options;
            $r->{status} = @options == 1 ? 'matched' : 'ambiguous';
            if (@options == 1) {
                my $s = $options[0];
                $r->{spool_id} = $s;
                $r->{expected_gross_g} = $gross{$s};
                $r->{remaining_net_g} = $remaining{$s};
            }
        }
    }

    my @results = map { $results{$_} } sort keys %results;
    return {
        results => \@results,
        tolerance_g => $tol,
        depleted_spools => \@excluded,
        duplicate_usage_events => $replays,
    };
}

my $usage_text = "Usage: perl recover.pl [--strict] INPUT.json\n";
my ($strict, $help);
Getopt::Long::Configure(qw(no_auto_abbrev no_ignore_case));
if (!GetOptions('strict' => \$strict, 'help' => \$help)) {
    print STDERR $usage_text;
    exit 2;
}
if ($help) { print $usage_text; exit 0 }
if (@ARGV != 1) { print STDERR $usage_text; exit 2 }
my $report;
my $ok = eval {
    open my $fh, '<:raw', $ARGV[0] or die "cannot read input: $!\n";
    die "input exceeds 2 MiB\n" if (-s $fh) > 2_097_152;
    my $bytes = do { local $/; <$fh> };
    my $data = JSON::PP->new->utf8->decode($bytes // '');
    $report = recover($data);
    1;
};
if (!$ok) {
    print STDERR "Input error: $@";
    exit 2;
}
print JSON::PP->new->utf8->pretty->canonical->encode($report);
exit($strict && grep({ $_->{status} ne 'matched' } @{ $report->{results} }) ? 1 : 0);
