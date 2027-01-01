#!/bin/sh
# rescan.t - the unwedge rescans a path the archive forgot, and only that:
# a file identical on both sides, or a directory whose whole tree is.
#
# FORGOTTEN_ARCHIVE: a path on BOTH replicas with the same size and mtime
# that the archive has no entry for, so every pass retries a create that can
# never succeed. Dropping temps does not reach it (manifestor, 2026-11-05:
# the unwedge fired and the streak ran on to 8); a scoped rescan commits the
# entry. So at the threshold, and once per fault, the unwedge rescans each
# path of that class through the same guarded runner as any pass, and
# leaves every other class alone.
. "$(dirname "$0")/harness_lib"
harness_init rescan

export CHARON_LIBEXEC=$HERE/libexec
export HOME=$T
export CHARON_CONFIG=$T/cfg
export CHARON_TRAITS_DIR=$T/st
export CHARON_STATE=$T/state
export UNISON_DIR=$T/uni
CFG=$T/cfg
mkdir -p "$CFG/profiles.d" "$CFG/sources.d" "$T/st" "$T/uni" "$T/.cache" \
         "$T/bin" "$T/state" "$T/src/D" "$T/cache/D"
printf 'PROVIDER=none\nMOUNT=%s\nCACHE_ROOT=%s\n' "$T/src" "$T/cache" \
  > "$CFG/sources.d/s.conf"
printf 'SOURCE=s:D\n' > "$CFG/profiles.d/docs.conf"
# resolving the profile's roots (which the classifier needs) wants traits
printf 'PROBED=2026-01-01T00:00:00+00:00\nWRITABLE=yes\nCASE=sensitive\n%s\n' \
  'TIMES=settable' > "$T/st/s"
printf 'PERMS=none\nLINKS=no\nFSTYPE=ext4\n' >> "$T/st/s"
PATH="$T/bin:$PATH"

CHARON_LIB_ONLY=1 . "$HERE/libexec/charon-sync"

# --- 0. the runner passes a scoped path through to unison, guards intact ---
# Real run_unison_guarded, with unison and the inhibitor stubbed: the scoped
# pass must reach unison as `-path <p>`, AFTER the pull-only flags.
cat > "$T/bin/unison" <<EOF
#!/bin/sh
printf '%s\n' "\$*" > "$T/unison.argv"
EOF
printf '#!/bin/sh\nexit 1\n' > "$T/bin/systemd-inhibit"   # denied: unprotected
printf '#!/bin/sh\necho "b false"\n' > "$T/bin/busctl"
for s in unison systemd-inhibit busctl; do
  chmod +x "$T/bin/$s"
  [ -x "$T/bin/$s" ] || fail "harness: stub $s is not executable"
done
CHARON_PULL_ONLY_ROOT=$T/src/D run_unison_guarded charon-docs "" "" "" \
  'some file.txt' >/dev/null 2>&1 || :
grep -q -- "-noupdate $T/src/D -path some file.txt\$" "$T/unison.argv" \
  || fail "the scoped pass did not reach unison as -path, after the pull-only"\
          "flags: $(cat "$T/unison.argv" 2>/dev/null)"
rm -f "$T/unison.argv"
run_unison_guarded charon-docs >/dev/null 2>&1 || :
grep -q -- '-path' "$T/unison.argv" \
  && fail "an ordinary pass gained a -path: $(cat "$T/unison.argv")" || :

# From here the runner is a recorder: what the unwedge ASKED for is the
# question, and a real unison has nothing to reconcile in this fixture.
run_unison_guarded() {
  printf '%s|%s\n' "$1" "$5" >> "$T/rescans"; return "${STUB_RC:-0}"
}
_fail3() {   # <path>: three identical failing passes, then the unwedge
  rm -rf "$T/state/failed"; : > "$T/rescans"
  printf 'Failed [%s]: Destination updated during synchronization\n' "$1" \
    > "$T/canned"
  for _i in 1 2 3; do record_failures docs 2 "$T/canned"; done
  unwedge_profile docs > "$T/out" 2>&1
}
_same() {   # <name>: identical on both replicas, size AND mtime
  printf 'same bytes\n' > "$T/src/D/$1"; cp -p "$T/src/D/$1" "$T/cache/D/$1"
}
_n=0

# --- 1. forgotten archive: rescanned, scoped to that path, and said ---
_same 'nyt words'
_fail3 'nyt words'
[ "$(cat "$T/rescans")" = 'charon-docs|nyt words' ] \
  || fail "a FORGOTTEN_ARCHIVE path was not rescanned on its own:" \
          "[$(cat "$T/rescans")] $(cat "$T/out")"
grep -q "'nyt words': archive entry committed" "$T/out" \
  || fail "the rescan's outcome was not reported: $(cat "$T/out")"
grep -q 'NOTHING it can do' "$T/out" \
  && fail "claimed it could do nothing after rescanning: $(cat "$T/out")" || :
_n=$((_n + 1))

# --- 2. once per fault: the next pass past the threshold does not repeat ---
: > "$T/rescans"; record_failures docs 2 "$T/canned"
unwedge_profile docs > "$T/out" 2>&1
[ ! -s "$T/rescans" ] || fail "rescanned again past the threshold"
_n=$((_n + 1))

# --- 3. a failed rescan hands over to a human with the remedy ---
STUB_RC=2; export STUB_RC
_fail3 'nyt words'
grep -q "'nyt words': the rescan exited 2, so this needs a human" "$T/out" \
  || fail "a failed rescan was not reported as needing a human:" \
          "$(cat "$T/out")"
grep -q -- "-path 'nyt words'" "$T/out" \
  || fail "the hand-over did not carry the command: $(cat "$T/out")"
unset STUB_RC
_n=$((_n + 1))

# --- 4. another class (content differs): no rescan, the honest message ---
printf 'one\n' > "$T/src/D/diff.txt"; printf 'other side\n' \
  > "$T/cache/D/diff.txt"
_fail3 diff.txt
[ ! -s "$T/rescans" ] || fail "a path that is NOT a forgotten archive entry" \
  "was rescanned: $(cat "$T/rescans")"
grep -q 'NOTHING it can do' "$T/out" \
  || fail "no temp and no rescan, but no hand-over: $(cat "$T/out")"
_n=$((_n + 1))

# --- 5. a forgotten entry WITH a stranded temp: drop it, then rescan ---
_same pdf.pdf
_tmp="$T/cache/D/.unison.pdf.pdf.dead01.unison.tmp"
printf 'partial' > "$_tmp"
_fail3 pdf.pdf
[ -e "$_tmp" ] && fail "the temp beside a forgotten entry was not dropped"
[ "$(cat "$T/rescans")" = 'charon-docs|pdf.pdf' ] \
  || fail "dropping the temp replaced the rescan: [$(cat "$T/rescans")]"
_n=$((_n + 1))

# --- 6. a forgotten DIRECTORY with the same tree: rescanned, scoped ---
# manifestor, 2026-12-31: a directory landed in the cache behind unison's
# back, identical to the remote's, and 99 passes retried creating it. The
# directories' own sizes and mtimes differ (FUSE against local, and the copy
# that made it), so only the entries decide.
_tree() {   # <root>: one populated directory, files dated alike
  mkdir -p "$1/Cal/tx (12)"
  printf 'opf\n' > "$1/Cal/tx (12)/metadata.opf"
  printf 'text\n' > "$1/Cal/tx (12)/tx - Unknown.txt"
  touch -d '2026-12-18 16:18' "$1/Cal/tx (12)/metadata.opf" \
    "$1/Cal/tx (12)/tx - Unknown.txt"
}
_tree "$T/src/D"; _tree "$T/cache/D"
touch -d '2026-12-31 18:06' "$T/cache/D/Cal"   # the directory's own date
# a temp inside the tree is never content, so it cannot make the trees differ
printf 'part' > "$T/cache/D/Cal/tx (12)/.unison.new.opf.abc123.unison.tmp"
_fail3 Cal
[ "$(cat "$T/rescans")" = 'charon-docs|Cal' ] \
  || fail "a forgotten directory with the same tree was not rescanned:" \
          "[$(cat "$T/rescans")] $(cat "$T/out")"
grep -q 'NOTHING it can do' "$T/out" \
  && fail "claimed it could do nothing after rescanning a dir: $(cat "$T/out")"
rm -f "$T/cache/D/Cal/tx (12)/.unison.new.opf.abc123.unison.tmp"
_n=$((_n + 1))

# --- 7. a forgotten directory whose tree DIFFERS: a human, no rescan ---
printf 'changed here\n' > "$T/cache/D/Cal/tx (12)/tx - Unknown.txt"
touch -d '2026-12-18 16:18' "$T/cache/D/Cal/tx (12)/tx - Unknown.txt"
_fail3 Cal
[ ! -s "$T/rescans" ] || fail "rescanned a forgotten directory whose tree" \
  "differs (size): $(cat "$T/rescans")"
grep -q 'NOTHING it can do' "$T/out" \
  || fail "a differing forgotten dir got no hand-over: $(cat "$T/out")"
printf 'text\n' > "$T/cache/D/Cal/tx (12)/tx - Unknown.txt"   # same size...
_fail3 Cal
[ ! -s "$T/rescans" ] || fail "rescanned a forgotten directory whose tree" \
  "differs (mtime): $(cat "$T/rescans")"
printf 'extra\n' > "$T/cache/D/Cal/only here.txt"
touch -d '2026-12-18 16:18' "$T/cache/D/Cal/tx (12)/tx - Unknown.txt"
_fail3 Cal
[ ! -s "$T/rescans" ] || fail "rescanned a forgotten directory with an" \
  "entry only one side has: $(cat "$T/rescans")"
rm -f "$T/cache/D/Cal/only here.txt"
_n=$((_n + 1))

# --- 8. a forgotten directory that is EMPTY in the cache: rmdir, no rescan ---
mkdir -p "$T/src/D/Emp/inner" "$T/cache/D/Emp"
printf 'x' > "$T/src/D/Emp/inner/f"
_fail3 Emp
[ -e "$T/cache/D/Emp" ] && fail "an empty forgotten cache dir was not removed"
[ -f "$T/src/D/Emp/inner/f" ] || fail "the remote side was touched"
[ ! -s "$T/rescans" ] || fail "rescanned where an rmdir was the lever"
grep -q "'Emp' was an EMPTY directory" "$T/out" \
  || fail "the rmdir was not reported: $(cat "$T/out")"
grep -q 'NOTHING it can do' "$T/out" \
  && fail "claimed it could do nothing after the rmdir: $(cat "$T/out")" || :
# ...but never a cache-only directory: that may be a folder waiting to upload
mkdir -p "$T/cache/D/Mine"
_fail3 Mine
[ -d "$T/cache/D/Mine" ] || fail "removed an empty dir the remote lacks"
_n=$((_n + 1))

pass "$_n cases, and the runner scopes a pass with -path"
