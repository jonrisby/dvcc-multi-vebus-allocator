#!/bin/sh
# DVCC multi-VE.Bus allocation: install on a Cerbo GX.
# Modifies root-filesystem files on the GX device. Read this script, pins.sh
# and restore.sh before running it. See ../README.md.
#
# Usage (as root on the Cerbo, from the unpacked kit directory):
#   ./install.sh --reason <text>  [--restart]
#
# Behaviour:
#   * refuses unless Venus version/build, systemcalc version and the
#     original file hashes all match pins.sh (no fuzzy patching, ever);
#   * verifies the payload against its SHA256SUMS and the pins;
#   * backs the originals up to /data (persistent) with their hashes;
#   * copies the two files atomically on a briefly read-write rootfs;
#   * installs the /data/rc.local boot hook (re-applies only on the same
#     pinned image; on any other image it refuses and records why);
#   * restarts dbus-systemcalc-py only with --restart, otherwise prints the
#     command. A restart pauses BOL refresh for a few seconds; the Multis
#     keep their last limit (5 min BOL timeout).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/pins.sh"

TICKET=''; RESTART=0
while [ $# -gt 0 ]; do
	case "$1" in
		--reason) TICKET=${2:-}; shift 2 ;;
		--restart) RESTART=1; shift ;;
		*) echo "unknown argument $1"; exit 64 ;;
	esac
done
[ -n "$TICKET" ] || { echo "refusing: --reason <text> is required"; exit 64; }
[ "$(id -u)" = 0 ] || die "must run as root"

PAY="$HERE/payload/$PIN_NAME"
( cd "$PAY" && sha256sum -c SHA256SUMS >/dev/null ) || die "payload checksum mismatch"
[ "$(sha "$PAY/delegates/dvcc.py")" = "$PIN_NEW_DVCC" ] || die "payload dvcc.py not the pinned build"
[ "$(sha "$PAY/delegates/multichargeallocation.py")" = "$PIN_NEW_MCA" ] || die "payload module not the pinned build"

state=$(installed_state)
log "installed state: $state (venus $(venus_version) build $(venus_build), systemcalc $(sc_version))"
case "$state" in
	patched) log "already installed"; ;;
	original) ;;
	*) die "unknown Venus/systemcalc version or modified files; not patching" ;;
esac

mkdir -p "$STATE_DIR/backup/$PIN_NAME"
B="$STATE_DIR/backup/$PIN_NAME"
if [ "$state" = original ]; then
	cp "$SC_DIR/delegates/dvcc.py" "$B/dvcc.py.orig"
	[ "$(sha "$B/dvcc.py.orig")" = "$PIN_ORIG_DVCC" ] || die "backup verification failed"
	echo "$PIN_ORIG_DVCC  dvcc.py.orig" > "$B/SHA256SUMS"

	ro=0; grep -q ' / [^ ]* ro[ ,]' /proc/mounts && ro=1
	[ $ro = 1 ] && mount -o remount,rw /
	trap '[ $ro = 1 ] && mount -o remount,ro / || true' EXIT
	cp "$PAY/delegates/multichargeallocation.py" "$SC_DIR/delegates/.multichargeallocation.py.new"
	cp "$PAY/delegates/dvcc.py" "$SC_DIR/delegates/.dvcc.py.new"
	sync
	mv "$SC_DIR/delegates/.multichargeallocation.py.new" "$SC_DIR/delegates/multichargeallocation.py"
	mv "$SC_DIR/delegates/.dvcc.py.new" "$SC_DIR/delegates/dvcc.py"
	sync
	[ "$(installed_state)" = patched ] || die "post-copy verification failed; run restore.sh"
fi

# Persistent kit copy and boot hook (rootfs is replaced by firmware updates).
mkdir -p "$STATE_DIR/kit"
cp "$HERE/pins.sh" "$HERE/reapply.sh" "$HERE/verify.sh" "$HERE/restore.sh" "$STATE_DIR/kit/"
chmod 755 "$STATE_DIR/kit/"*.sh
rm -rf "$STATE_DIR/kit/payload"; cp -r "$HERE/payload" "$STATE_DIR/kit/"
HOOK="[ -x $STATE_DIR/kit/reapply.sh ] && $STATE_DIR/kit/reapply.sh &  # dvcc-mca-hook"
[ -f /data/rc.local ] || { echo '#!/bin/sh' > /data/rc.local; chmod 755 /data/rc.local; }
grep -q 'dvcc-mca-hook' /data/rc.local || echo "$HOOK" >> /data/rc.local
echo "installed $(date -u +%FT%TZ) reason=$TICKET pin=$PIN_NAME" > "$STATE_DIR/status"
log "files installed with reason: $TICKET"

if [ $RESTART = 1 ]; then
	log "restarting dbus-systemcalc-py"
	svc -t "$SC_SERVICE"
	sleep 15
	"$HERE/verify.sh" || die "verification failed after restart; see verify output, consider restore.sh"
else
	log "not restarted. To activate: svc -t $SC_SERVICE ; then ./verify.sh"
fi
