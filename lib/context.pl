use strict;
use warnings;

# Builds the local context pack for a review:
#   context.pl <worktree> <diff> <mode> <previous-review> <changed-out> <references-out>
# changed-out has the current line-numbered content of changed files (and, in
# update mode, files cited by the previous review). references-out has bounded
# git grep matches for identifiers used in changed lines.

my ($wt, $diff, $mode, $prev, $changed_out, $refs_out) = @ARGV;
die "usage: context.pl <worktree> <diff> <mode> <prev> <changed-out> <references-out>\n"
    unless @ARGV == 6;

my %STOP = map { $_ => 1 } qw(
    about above after again against all also among and any are because been
    before being below between both but can cannot could did does doing down
    during each else elsif end enum export extends false finally for from
    function get has have here how if implements import in include instanceof
    interface into is item its itself just let like local make many may more
    most my new next no not null of off on once only or other our out over
    package private protected public readonly require return set should since
    some static string super switch that the their them then there these they
    this those through throw to true try type typeof under undefined unless
    until use using value var void was were what when where which while with
    without would yield
);

my (@files, %file_seen, %idents);

sub add_file {
    my ($path) = @_;
    return if $path eq '' || $path =~ m{^/} || $path =~ m{(^|/)\.\.(/|$)};
    return if $file_seen{$path}++;
    push @files, $path;
}

open(my $dfh, '<', $diff) or die "context: cannot read $diff: $!\n";
while (my $line = <$dfh>) {
    if ($line =~ /^\+\+\+ b\/(.+?)\s*$/) {
        add_file($1);
    } elsif ($line =~ /^[+-]/ && $line !~ /^(?:\+\+\+|---)/) {
        my $text = substr($line, 1);
        while ($text =~ /([A-Za-z_][A-Za-z0-9_]{3,31})/g) {
            my $id = $1;
            $idents{$id}++ unless $STOP{$id};
        }
    }
}
close $dfh;

if ($mode eq 'update' && defined $prev && $prev ne '' && -s $prev) {
    open(my $pfh, '<', $prev) or die "context: cannot read $prev: $!\n";
    while (my $line = <$pfh>) {
        while ($line =~ /`([A-Za-z0-9_.\/-]+):[0-9]+/g) {
            add_file($1);
        }
    }
    close $pfh;
}

my $wrote = 0;
open(my $cfh, '>', $changed_out) or die "context: cannot write $changed_out: $!\n";
for my $path (@files) {
    my $full = "$wt/$path";
    next unless -f $full;
    my $size = -s $full;
    if ($size > 200000) {
        print $cfh "### $path\n[Skipped: file is larger than 200000 bytes.]\n\n";
        $wrote = 1;
        next;
    }
    open(my $fh, '<:raw', $full) or next;
    local $/;
    my $body = <$fh>;
    close $fh;
    $body = '' unless defined $body;
    next if index($body, "\0") >= 0;
    $body =~ s/\r\n/\n/g;
    my @lines = split /\n/, $body, -1;
    pop @lines if @lines && $lines[-1] eq '' && $body =~ /\n\z/;
    print $cfh "### $path\n";
    my $number = 0;
    for my $line (@lines) {
        $number++;
        print $cfh sprintf("%5d| %s\n", $number, $line);
    }
    print $cfh "\n";
    $wrote = 1;
}
print $cfh "None.\n" unless $wrote;
close $cfh;

my @symbols = sort { $idents{$b} <=> $idents{$a} || $a cmp $b } keys %idents;
splice(@symbols, 30) if @symbols > 30;

open(my $rfh, '>', $refs_out) or die "context: cannot write $refs_out: $!\n";
if (!@symbols) {
    print $rfh "None.\n";
    close $rfh;
    exit 0;
}
my @cmd = ('git', '-C', $wt, 'grep', '-n', '-I', '-w', '-F', '--max-count=20');
push @cmd, map { ('-e', $_) } @symbols;
push @cmd, '--', '.';
my $pid = open(my $grep, '-|', @cmd);
if (!$pid) {
    print $rfh "None.\n";
    close $rfh;
    exit 0;
}
my $bytes = 0;
while (my $line = <$grep>) {
    last if $bytes >= 80000;
    print $rfh $line;
    $bytes += length($line);
}
close $grep;
print $rfh "None.\n" if $bytes == 0;
close $rfh;
