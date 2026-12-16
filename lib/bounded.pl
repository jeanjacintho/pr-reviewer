use strict;
use warnings;

# Truncates text from STDIN to a byte budget. mode=head keeps the head (diff,
# rules, review); mode=tail keeps the first status line plus the tail.
#   bounded.pl <limit-bytes> <label> [head|tail]
my ($limit, $label, $mode) = @ARGV;
$mode //= 'head';
local $/;
my $text = <STDIN>;
$text = '' unless defined $text;
my $size = length($text);
if ($size <= $limit) { print $text; exit 0; }
if ($mode eq 'tail') {
    my ($first, $rest) = split /\n/, $text, 2;
    print "$first\n" if defined $rest;
    print "[Truncated $label: omitted ", $size - $limit, " bytes; kept the first line and the last $limit bytes.]\n";
    print substr($text, $size - $limit);
} else {
    print substr($text, 0, $limit);
    print "\n[Truncated $label: kept $limit of $size bytes; read the worktree for the rest.]\n";
}
