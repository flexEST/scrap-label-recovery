use strict;
use warnings;
use Test::More;
use File::Temp qw(tempfile);
use JSON::PP;
use IPC::Open3;
use Symbol qw(gensym);

sub run {
    my (@args) = @_;
    my $err = gensym;
    my $pid = open3(my $in, my $out, $err, $^X, 'recover.pl', @args);
    close $in;
    my $output = do { local $/; <$out> // '' };
    my $errors = do { local $/; <$err> // '' };
    waitpid($pid, 0);
    return ($? >> 8, $output, $errors);
}

sub fixture {
    open my $f, '<', 'examples/print-room.json' or die $!;
    return decode_json(do { local $/; <$f> });
}

sub temporary {
    my ($data, @options) = @_;
    my ($f, $file) = tempfile(UNLINK => 1);
    print {$f} encode_json($data);
    close $f;
    return run(@options, $file);
}

my ($code, $output, $err) = run('examples/print-room.json');
is($code, 0, 'default audit permits findings');
is($err, '', 'clean diagnostic stream');
my $report = decode_json($output);
my @r = @{ $report->{results} };
is_deeply([map { $_->{status} } @r], [qw(matched matched ambiguous no_match)], 'four expected outcomes');
is_deeply($r[0]{candidates}, [qw(PLA-A1 PLA-B2)], 'both spools fit locally at inclusive tolerance');
is_deeply($r[0]{feasible_candidates}, ['PLA-A1'], 'one-to-one constraint resolves the first tray');
is($r[1]{remaining_net_g}, 291, 'tare is excluded from remaining net stock');
is($report->{duplicate_usage_events}, 1, 'exact print-job replay is ignored');
is_deeply($report->{depleted_spools}, ['ABS-E5'], 'empty spool is excluded');
is((run('--strict', 'examples/print-room.json'))[0], 1, 'strict reports review findings');

my $d = fixture();
$d->{observations} = [$d->{observations}[1]];
is((temporary($d, '--strict'))[0], 0, 'strict succeeds for an unambiguous remnant');
push @{ $d->{observations} }, { id => 'tray-5', gross_g => 422, material => 'PLA' };
my @contested = @{ decode_json((temporary($d))[1])->{results} };
is_deeply([map { $_->{status} } @contested], [qw(contention contention)], 'does not assign the same spool twice');
ok(!exists($contested[0]{spool_id}) && !exists($contested[1]{spool_id}), 'neither contending observation claims ID');

$d = fixture();
$d->{observations}[0]{material} = 'ABS';
is(decode_json((temporary($d))[1])->{results}[0]{status}, 'no_match', 'known material constrains weight matches');

$d = fixture();
$d->{usage}[-1]{used_g}++;
my @failure = temporary($d);
is($failure[0], 2, 'conflicting replay is invalid');
is($failure[1], '', 'no report for invalid ledger');
like($failure[2], qr/conflicting replay/, 'conflicting replay explains rejection');

$d = fixture();
$d->{usage}[0]{used_g} = 701;
@failure = temporary($d);
is($failure[0], 2, 'overdraw is invalid');
like($failure[2], qr/exceeds opening weight/, 'overdraw diagnostic');

$d = fixture();
push @{ $d->{observations} }, $d->{observations}[0];
@failure = temporary($d);
is($failure[0], 2, 'duplicate observation ID is rejected');
like($failure[2], qr/duplicate observation/, 'duplicate observation diagnostic');

$d = fixture();
@{ $d->{$_} } = reverse @{ $d->{$_} } for qw(spools usage observations);
is((temporary($d))[1], $output, 'report is order independent');

done_testing();
