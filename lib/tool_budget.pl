use strict;
use warnings;
use JSON::PP qw(decode_json);

# Claude Code PreToolUse hook that enforces a per-review Read budget.
#   tool_budget.pl <state-file> <max-calls> <max-bytes>
# Exit 0 allows the call; exit 2 denies it and explains why to the model.

my ($state, $max_calls, $max_bytes) = @ARGV;
$max_calls //= 8;
$max_bytes //= 160000;

local $/;
my $raw = <STDIN>;
my $data = eval { decode_json(defined $raw ? $raw : '{}') } || {};
my ($calls, $total) = (0, 0);
if (open(my $in, '<', $state)) {
    my $line = <$in>;
    close $in;
    if (defined $line && $line =~ /^(\d+)\s+(\d+)/) {
        ($calls, $total) = ($1, $2);
    }
}

$calls++;
my $tool = $data->{tool_name} // '';
my $path = $data->{tool_input}{file_path} // '';
my $size = ($tool eq 'Read' && $path ne '' && -f $path) ? -s $path : 0;
my $reason = '';
if ($tool ne 'Read') {
    $reason = 'Only Read is available; answer with the supplied context.';
} elsif ($calls > $max_calls) {
    $reason = "Read budget exhausted ($max_calls calls); answer with the supplied context.";
} elsif ($total + $size > $max_bytes) {
    $reason = "Read size budget exhausted ($max_bytes bytes); answer with the supplied context.";
} else {
    $total += $size;
}

open(my $out, '>', $state) or do {
    print STDERR "tool_budget: cannot write $state: $!\n";
    exit 2;
};
print $out "$calls $total\n";
close $out;

if ($reason ne '') {
    print STDERR "$reason\n";
    exit 2;
}
exit 0;
