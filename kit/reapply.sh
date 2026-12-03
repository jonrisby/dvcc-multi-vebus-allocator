#!/bin/sh
# DVCC multi-VE.Bus allocation: boot-time re-apply (called from
# /data/rc.local).
#
# A firmware update replaces the rootfs and silently restores stock DVCC,
# i.e. the duplicated charge-current limit. This script never treats that
# as safe and never patches an image it does not know:
#   * same pinned image, original files -> re-apply and restart systemcalc;
#   * already patched                    -> nothing;
#   * anything else                      -> refuse, record why in
#     /data/dvcc-mca/status, log it. /Dvcc/MultiAllocation/Version is
#     then absent on com.victronenergy.system; an independent guard should
#     react by inhibiting the second unit's charger and alerting, not by
#     accepting duplicated CCL.
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/pins.sh"
sleep 30   # let the services settle after boot
state=$(installed_state)
case "$state" in
	patched) log "boot: allocation present"; echo "active $(date -u +%FT%TZ) pin=$PIN_NAME" > "$STATE_DIR/status"; exit 0 ;;
	original) ;;
	*) die "boot: unknown image venus=$(venus_version) build=$(venus_build) systemcalc=$(sc_version) dvcc=$(sha "$SC_DIR/delegates/dvcc.py"); allocation NOT active" ;;
esac
PAY="$HERE/payload/$PIN_NAME"
( cd "$PAY" && sha256sum -c SHA256SUMS >/dev/null ) || die "boot: payload checksum mismatch"
ro=0; grep -q ' / [^ ]* ro[ ,]' /proc/mounts && ro=1
[ $ro = 1 ] && mount -o remount,rw /
cp "$PAY/delegates/multichargeallocation.py" "$SC_DIR/delegates/.multichargeallocation.py.new"
cp "$PAY/delegates/dvcc.py" "$SC_DIR/delegates/.dvcc.py.new"
sync
mv "$SC_DIR/delegates/.multichargeallocation.py.new" "$SC_DIR/delegates/multichargeallocation.py"
mv "$SC_DIR/delegates/.dvcc.py.new" "$SC_DIR/delegates/dvcc.py"
sync
[ $ro = 1 ] && mount -o remount,ro /
[ "$(installed_state)" = patched ] || die "boot: re-apply verification failed"
svc -t "$SC_SERVICE"
log "boot: re-applied on pinned image, systemcalc restarted"
echo "reapplied $(date -u +%FT%TZ) pin=$PIN_NAME" > "$STATE_DIR/status"
