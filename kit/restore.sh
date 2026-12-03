#!/bin/sh
# DVCC multi-VE.Bus allocation: restore the stock dvcc.py.
#
# WARNING: stock DVCC sends the full charge-current remainder to BOTH
# MultiPlus-II systems (duplicated CCL: up to ~2x the BMS limit, measured
# 59 Ah above CCL over 12 taper nights). Restoring is therefore NOT a safe
# fallback on its own. It is refused unless the operator confirms that an
# independent charge inhibit of the second unit is in place (for example a
# relay on its charger-inhibit input), or explicitly accepts duplicated CCL.
#
# Usage: ./restore.sh --reason <text> \
#            (--second-charger-inhibited | --accept-duplicated-ccl) [--restart]
#        ./restore.sh --soft   # no file changes: set Mode 0 only (same caveat)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/pins.sh"
TICKET=''; ACK=''; RESTART=0; SOFT=0
while [ $# -gt 0 ]; do
	case "$1" in
		--reason) TICKET=${2:-}; shift 2 ;;
		--second-charger-inhibited|--accept-duplicated-ccl) ACK=$1; shift ;;
		--restart) RESTART=1; shift ;;
		--soft) SOFT=1; shift ;;
		*) echo "unknown argument $1"; exit 64 ;;
	esac
done
[ -n "$TICKET" ] || { echo "refusing: --reason <text> is required"; exit 64; }
[ -n "$ACK" ] || { echo "refusing: restoring stock DVCC re-enables duplicated CCL; pass --second-charger-inhibited or --accept-duplicated-ccl"; exit 64; }
[ "$(id -u)" = 0 ] || die "must run as root"

if [ $SOFT = 1 ]; then
	dbus -y com.victronenergy.settings /Settings/DvccMultiAllocation/Mode SetValue 0
	log "Mode set to 0 (stock duplicated CCL) with reason: $TICKET ack=$ACK"
	exit 0
fi

B="$STATE_DIR/backup/$PIN_NAME"
[ "$(sha "$B/dvcc.py.orig")" = "$PIN_ORIG_DVCC" ] || die "backup missing or not the pinned original"
st=$(installed_state)
[ "$st" = patched ] || [ "$st" = original ] || die "installed files unknown ($st); manual review required"

# Remove the boot hook first so a reboot cannot re-apply.
[ -f /data/rc.local ] && { grep -v 'dvcc-mca-hook' /data/rc.local > /data/rc.local.new || true; mv /data/rc.local.new /data/rc.local; chmod 755 /data/rc.local; }

if [ "$st" = patched ]; then
	ro=0; grep -q ' / [^ ]* ro[ ,]' /proc/mounts && ro=1
	[ $ro = 1 ] && mount -o remount,rw /
	trap '[ $ro = 1 ] && mount -o remount,ro / || true' EXIT
	cp "$B/dvcc.py.orig" "$SC_DIR/delegates/.dvcc.py.new"; sync
	mv "$SC_DIR/delegates/.dvcc.py.new" "$SC_DIR/delegates/dvcc.py"
	rm -f "$SC_DIR/delegates/multichargeallocation.py"; sync
fi
[ "$(installed_state)" = original ] || die "restore verification failed"
echo "restored $(date -u +%FT%TZ) reason=$TICKET ack=$ACK" > "$STATE_DIR/status"
log "stock dvcc.py restored with reason: $TICKET ($ACK)"
if [ $RESTART = 1 ]; then svc -t "$SC_SERVICE"; log "dbus-systemcalc-py restarted"
else log "not restarted. To activate: svc -t $SC_SERVICE"; fi
# Settings under /Settings/DvccMultiAllocation are left in place; stock
# systemcalc ignores them.
