#!/bin/sh
# stop.t - a mount unit's stop never takes down a mount it did not make.
#
# systemd runs ExecStop also when the main process exits by itself, and then
# sets no MAINPID. The mount unit's main process IS the mount's daemon, so a
# stop with INVOCATION_ID set and no MAINPID, facing a mount that still
# answers, is looking at someone else's daemon: a start that found the source
# "already mounted" exited 0, and its stop then unmounted the live ~/gdrive
# (2026-12-16). A dead husk has no owner and is still cleared, and a stop by
# hand or while our daemon lives unmounts as before.
. "$(dirname "$0")/harness_lib"
harness_init stop

export HOME=$T
export XDG_CONFIG_HOME=$T/.config
export CHARON_REMOTE=testremote
unset INVOCATION_ID MAINPID NOTIFY_SOCKET
mkdir -p "$T/bin" "$T/testremote" "$XDG_CONFIG_HOME/charon/sources.d"
printf 'PROVIDER=rclone\nREMOTE=testremote\nMOUNT=%s\n' "$T/testremote" \
  > "$XDG_CONFIG_HOME/charon/sources.d/default.conf"
for s in unison systemd-run systemctl; do
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/$s"
done
printf '#!/bin/sh\nexit 1\n' > "$T/bin/mountpoint"   # gone after unmounting
printf '#!/bin/sh\necho testremote:\n' > "$T/bin/rclone"
# The unmounter RECORDS, and empties the fake mount table as a real one would.
for s in fusermount3 fusermount; do
  cat > "$T/bin/$s" <<EOF
#!/bin/sh
echo "\$*" >> "$T/calls"
: > "$T/mountinfo"
EOF
done
for s in unison systemd-run systemctl mountpoint rclone fusermount3 \
         fusermount; do
  chmod +x "$T/bin/$s"
  [ -x "$T/bin/$s" ] || fail "harness: stub $s is not executable"
done

_stop() {   # [VAR=value ...] -> runs `charon mount stop`, sets _rc
  : > "$T/calls"
  _rc=0
  env PATH="$T/bin:$PATH" "$@" sh "$HERE/bin/charon" mount stop \
    > "$T/out" 2>&1 || _rc=$?
}
_n=0

# --- 1. ExecStop after our daemon exited, a LIVE mount: leave it ---
fake_mounted "$T/testremote"
_stop INVOCATION_ID=x
[ "$_rc" = 0 ] || fail "stop after exit exited $_rc: $(cat "$T/out")"
[ ! -s "$T/calls" ] \
  || fail "stop after exit unmounted someone else's mount: $(cat "$T/calls")"
grep -q 'did not start' "$T/out" \
  || fail "stop after exit did not say why: $(cat "$T/out")"
_n=$((_n + 1))

# --- 2. ExecStop while our daemon lives: unmount as before ---
fake_mounted "$T/testremote"
_stop INVOCATION_ID=x MAINPID=4242
[ "$_rc" = 0 ] || fail "stop while alive exited $_rc: $(cat "$T/out")"
[ "$(cat "$T/calls")" = "-u $T/testremote" ] \
  || fail "stop while alive: expected one unmount, got: $(cat "$T/calls")"
_n=$((_n + 1))

# --- 3. by hand (no INVOCATION_ID): unmount as before ---
fake_mounted "$T/testremote"
_stop
[ "$_rc" = 0 ] || fail "stop by hand exited $_rc: $(cat "$T/out")"
[ "$(cat "$T/calls")" = "-u $T/testremote" ] \
  || fail "stop by hand: expected one unmount, got: $(cat "$T/calls")"
_n=$((_n + 1))

# --- 4. ExecStop after exit, a DEAD husk (no daemon): still cleared ---
# A husk answers stat with ENOTCONN; this stub says so for that path only.
mkdir -p "$T/gone"
cat > "$T/bin/stat" <<EOF
#!/bin/sh
for a; do
  [ "\$a" = "$T/gone" ] \
    && { echo "stat: \$a: Transport endpoint is not connected" >&2; exit 1; }
done
exec /usr/bin/stat "\$@"
EOF
chmod +x "$T/bin/stat"
[ -x "$T/bin/stat" ] || fail "harness: stub stat is not executable"
printf 'PROVIDER=rclone\nREMOTE=testremote\nMOUNT=%s\n' "$T/gone" \
  > "$XDG_CONFIG_HOME/charon/sources.d/default.conf"
fake_mounted "$T/gone"
_stop INVOCATION_ID=x
[ "$_rc" = 0 ] || fail "stop on a husk exited $_rc: $(cat "$T/out")"
[ "$(cat "$T/calls")" = "-uz $T/gone" ] \
  || fail "stop on a husk: expected a lazy detach, got: $(cat "$T/calls")"
_n=$((_n + 1))

pass "$_n cases"
