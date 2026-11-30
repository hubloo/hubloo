#!/usr/bin/env bash
# Gives every file and directory git tracks a modification time derived from its content: the hash
# git holds for it, read as a time between 2000 and 2008.
#
# The build caches decide what to compile again from the modification times: go test for the files a
# test read, SwiftPM and Xcode for every source. A checkout writes every file at the time of the
# checkout, so in CI a restored cache would compile everything again. With this, a file keeps its
# time from one checkout to the next while its content stays the same, and gets another as soon as
# it changes.
#
# Run it at the root of a clean checkout, before the tests: the times come from the commit, so a
# file changed since would keep the time of its committed content.
set -euo pipefail

if ! git diff --quiet HEAD --; then
	echo "the tree has changes: the times would not follow them" >&2
	exit 1
fi

git ls-tree -r -t -z --format='%(objectmode) %(objectname) %(path)' HEAD |
	perl -0 -MTime::HiRes=utime -ne '
		chomp;
		my ($mode, $hash, $path) = split / /, $_, 3;
		next if $mode eq "120000" || $mode eq "160000";  # symbolic links, submodules
		# 28 bits of the hash as seconds after 2000-01-01, 20 more as the fraction of a second.
		my $time = 946684800 + hex(substr($hash, 0, 7)) + hex(substr($hash, 7, 5)) / 1048576;
		utime($time, $time, $path) or die "set the time of $path: $!\n";
	'
