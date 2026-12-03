#!/bin/sh
# DVCC multi-VE.Bus allocation: read-only verification on the Cerbo.
# Makes no writes to D-Bus, settings or files: output goes to stdout only.
#
# Exit 0 only if: files are the pinned patched build, the status paths are
# published with Version 1 and State 1 (active) or 0 (stock: single Multi or
# Mode 0, reported as a warning), and the sum of both BOL charge currents is
# within the published budget and not above the BMS CCL.
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/pins.sh"
fail=0
# dbus -y prints some types as "value = 600.0"; strip that prefix and quotes.
get() { dbus -y "$1" "$2" GetValue 2>/dev/null | tr -d "'" | sed 's/^value = //' ; }
num() { case "$1" in ''|*[!0-9.-]*) echo '';; *) echo "$1";; esac; }

echo "venus $(venus_version) build $(venus_build), systemcalc $(sc_version)"
st=$(installed_state); echo "files: $st"
[ "$st" = patched ] || { echo "FAIL: files are not the pinned patched build"; fail=1; }
[ -f "$STATE_DIR/status" ] && echo "status: $(cat "$STATE_DIR/status")"

SYS=com.victronenergy.system
ver=$(get $SYS /Dvcc/MultiAllocation/Version); state=$(get $SYS /Dvcc/MultiAllocation/State)
budget=$(num "$(get $SYS /Dvcc/MultiAllocation/Budget)"); alloc=$(num "$(get $SYS /Dvcc/MultiAllocation/Allocated)")
echo "allocation: version=$ver state=$state budget=$budget allocated=$alloc eligible=$(get $SYS /Dvcc/MultiAllocation/Eligible)"
echo "detail: $(get $SYS /Dvcc/MultiAllocation/Detail)"
[ "$ver" = "$MCA_VERSION" ] || { echo "FAIL: /Dvcc/MultiAllocation/Version is not $MCA_VERSION"; fail=1; }
case "$state" in
	1) ;;
	0) echo "WARN: state 0 (stock path: Mode 0, control of secondary Multis off, or one Multi)";;
	2) echo "WARN: state 2 (BMS lost: limits zeroed once)";;
	3) echo "FAIL: state 3 (allocator exception, equal-split fallback)"; fail=1;;
	*) echo "FAIL: unexpected state '$state'"; fail=1;;
esac

bms=$(get $SYS /ActiveBmsService); ccl=$(num "$(get "$bms" /Info/MaxChargeCurrent)")
sum=0; n=0
for s in $(dbus -y 2>/dev/null | grep '^com.victronenergy.vebus\.'); do
	b=$(num "$(get "$s" /BatteryOperationalLimits/MaxChargeCurrent)"); i=$(num "$(get "$s" /Dc/0/Current)")
	echo "$s: BOL charge=$b A, DC current=$i A, AC in connected=$(get "$s" /Ac/ActiveIn/Connected)"
	[ -n "$b" ] && sum=$(awk "BEGIN{print $sum+$b}") && n=$((n+1))
done
echo "BMS $bms CCL=$ccl A; sum of BOL charge limits=$sum A over $n systems"
if [ "$state" = 1 ] && { [ -z "$ccl" ] || [ $n -lt 2 ]; }; then
	echo "FAIL: could not read the BMS CCL or both BOL limits; budget checks not possible"; fail=1
fi
if [ -n "$ccl" ] && [ "$state" = 1 ]; then
	awk "BEGIN{exit !($sum <= $ccl)}" || { echo "FAIL: sum of BOL limits above BMS CCL"; fail=1; }
	[ -n "$budget" ] && { awk "BEGIN{exit !($sum <= $budget + 0.5)}" || { echo "FAIL: sum above published budget"; fail=1; }; }
fi
if grep -q 'Multi charge allocation' /var/log/dbus-systemcalc-py/current 2>/dev/null; then
	echo "WARN: allocation errors in /var/log/dbus-systemcalc-py/current:"
	grep 'Multi charge allocation' /var/log/dbus-systemcalc-py/current | tail -5
fi
[ $fail = 0 ] && echo "VERIFY OK" || echo "VERIFY FAILED"
exit $fail
