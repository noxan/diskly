#!/bin/sh
# Scan accounting: shared data counts once, and the app model's totals. `make check`.
set -eu
t=$(mktemp -d)
vol=/Volumes/DisklyCheck$$
trap 'hdiutil detach -quiet -force "$vol" 2>/dev/null || true; rm -rf "$t"
      defaults delete modelcheck 2>/dev/null || true' EXIT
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
# A resource fork grows a clone without changing its clone id. Each size of an
# id counts in full, so the shared 4 MiB shows twice: never less than on disk.
rm -rf "$t/d"; mkdir "$t/d"
/bin/dd if=/dev/urandom of="$t/d/a" bs=1m count=4 2>/dev/null
/bin/cp -c "$t/d/a" "$t/d/grown"
/usr/bin/xattr -wx com.apple.ResourceFork "$(/bin/dd if=/dev/urandom bs=1k count=100 2>/dev/null | xxd -p | tr -d '\n')" "$t/d/grown"
sync
want=$((4194304 + $(/usr/bin/stat -f %b "$t/d/grown") * 512))
got=$(size)
[ "$want" -gt 8388608 ] && [ "$got" -eq "$want" ] || { echo "FAIL grown clone: $got bytes, want $want"; exit 1; }
echo "ok: hardlink, clone, diverged clone, grown clone"

# The app model, on a throwaway volume ("Not in scan" needs a whole disk).
hdiutil create -quiet -size 100m -fs APFS -volname "${vol##*/}" "$t/vol.dmg"
hdiutil attach -quiet -nobrowse "$t/vol.dmg"
cp bench/check.swift "$t/main.swift"    # top-level code needs this name
swiftc -swift-version 5 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
  "$t/main.swift" $(ls Diskly/*.swift | grep -v -e DisklyApp -e UpdaterController) -o "$t/modelcheck"
"$t/modelcheck" "$vol"
