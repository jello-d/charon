#!/bin/sh
# ready.t - the mount unit is "started" only once the mount answers.
#
# A sync is ordered After= its source's mount unit. While that unit was
# Type=simple, "started" meant forked, so a sync could run against a
# mountpoint rclone had not yet filled and fault on "not available": seen
# after a reboot on manifold, reproduced 1 run in 6 by restarting the unit.
# The unit is Type=notify now and rclone says READY itself. Three things have
# to hold, and each is a way to quietly lose the fix:
#   - the rendered unit says Type=notify
#   - charon says NOTHING before handing over to rclone: an early READY
#     would put the race straight back
#   - a source that is already mounted says READY before exiting, because a
#     notify service that exits 0 silently fails with result=protocol, and
#     Restart=on-failure would then retry it every 10s forever
. "$(dirname "$0")/harness_lib"
harness_init ready

export HOME=$T
export XDG_CONFIG_HOME=$T/.config
export CHARON_REMOTE=testremote
unset NOTIFY_SOCKET
mkdir -p "$T/bin" "$T/testremote" "$XDG_CONFIG_HOME/charon"
for s in unison mountpoint systemd-run; do
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/$s"; chmod +x "$T/bin/$s"
done
# systemctl RECORDS, and the record is asserted below: a stub that is not
# executable is skipped by PATH, so the REAL `systemctl --user` runs and
# HOME=$T sandboxes nothing (this file's first version did exactly that, and
# enabled a mount instance on the live box).
cat > "$T/bin/systemctl" <<EOF
#!/bin/sh
echo "\$*" >> "$T/systemctl.log"
exit 0
EOF
printf '#!/bin/sh\necho "ii  unison  2.53"\n' > "$T/bin/dpkg"
# Each stub RECORDS that it ran, so the order of hand-off is observable.
cat > "$T/bin/systemd-notify" <<EOF
#!/bin/sh
echo "notify \$*" >> "$T/calls"
EOF
cat > "$T/bin/rclone" <<EOF
#!/bin/sh
case "\$1" in
  listremotes) echo testremote: ;;
  mount) echo "rclone mount" >> "$T/calls" ;;
esac
exit 0
EOF
chmod +x "$T/bin/dpkg" "$T/bin/systemd-notify" "$T/bin/rclone" \
  "$T/bin/systemctl"
# PRE-FLIGHT, before anything can reach the live user manager.
for _s in systemctl systemd-notify rclone dpkg unison mountpoint systemd-run; do
  [ -x "$T/bin/$_s" ] || fail "harness: stub $_s is not executable"
done
mkdir -p "$XDG_CONFIG_HOME/charon/sources.d"
printf 'PROVIDER=rclone\nREMOTE=testremote\nMOUNT=%s\n' "$T/testremote" \
  > "$XDG_CONFIG_HOME/charon/sources.d/default.conf"

_run() {   # [NOTIFY_SOCKET value] -> runs `charon mount run`, sets _rc
  : > "$T/calls"
  _rc=0
  if [ -n "${1:-}" ]; then
    NOTIFY_SOCKET=$1 PATH="$T/bin:$PATH" sh "$HERE/bin/charon" mount run \
      > "$T/out" 2>&1 || _rc=$?
  else
    PATH="$T/bin:$PATH" sh "$HERE/bin/charon" mount run \
      > "$T/out" 2>&1 || _rc=$?
  fi
}
_n=0

# --- 1. the unit text ---
PATH="$T/bin:$PATH" sh "$HERE/bin/charon" mount install > "$T/out" 2>&1 \
  || fail "mount install failed: $(cat "$T/out")"
grep -q 'enable' "$T/systemctl.log" 2>/dev/null \
  || fail "the systemctl stub was never called, so the real one may have been"
_u=$XDG_CONFIG_HOME/systemd/user/charon-mount@.service
[ -f "$_u" ] || fail "mount install wrote no unit at $_u"
grep -qx 'Type=notify' "$_u" \
  || fail "the mount unit is not Type=notify: $(grep '^Type=' "$_u")"
_n=$((_n + 1))

# --- 2. not mounted, under systemd: rclone and NOTHING before it ---
fake_mounted "$T/elsewhere"          # the table holds no entry for the source
_run /fake/notify.sock
[ "$_rc" = 0 ] || fail "run (not mounted) exited $_rc: $(cat "$T/out")"
[ "$(cat "$T/calls")" = "rclone mount" ] \
  || fail "not mounted: expected only rclone's mount, got: $(cat "$T/calls")"
_n=$((_n + 1))

# --- 3. already mounted, under systemd: READY, then a clean exit ---
fake_mounted "$T/testremote"
_run /fake/notify.sock
[ "$_rc" = 0 ] || fail "run (already mounted) exited $_rc: $(cat "$T/out")"
[ "$(cat "$T/calls")" = "notify --ready" ] \
  || fail "already mounted: expected READY and no mount, got:" \
          "$(cat "$T/calls")"
_n=$((_n + 1))

# --- 4. already mounted, NOT under systemd: nothing to tell anyone ---
_run
[ "$_rc" = 0 ] || fail "run (by hand) exited $_rc: $(cat "$T/out")"
[ ! -s "$T/calls" ] \
  || fail "by hand: nothing should run, got: $(cat "$T/calls")"
_n=$((_n + 1))

pass "$_n cases"
