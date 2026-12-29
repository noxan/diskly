#!/bin/sh
# Shared data counts once: hardlink, APFS clone, diverged clone. `make check`.
set -eu
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
swiftc cli/diskly.swift Diskly/Scanner.swift -o "$t/cli"
mkdir "$t/d" "$t/d/sub"
size() { sync; "$t/cli" "$t/d" --json | plutil -extract bytes raw -; }
expect() { got=$(size); [ "$got" -eq $(($1 * 1048576)) ] || { echo "FAIL $2: $got bytes, want $1 MiB"; exit 1; }; }

/bin/dd if=/dev/urandom of="$t/d/a" bs=1m count=4 2>/dev/null
ln "$t/d/a" "$t/d/sub/hard"
expect 4 hardlink
/bin/cp -c "$t/d/a" "$t/d/sub/clone"
expect 4 clone
# A clone modified afterwards is charged in full (truly uses 5 MiB, reports 8):
# never less than what is on disk.
/bin/dd if=/dev/urandom of="$t/d/sub/clone" bs=1m count=1 conv=notrunc 2>/dev/null
expect 8 "diverged clone"
echo "ok: hardlink, clone, diverged clone"
