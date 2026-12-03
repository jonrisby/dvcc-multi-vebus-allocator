#!/bin/sh
# Offline test of the deployment kit in a bubblewrap sandbox with a fake
# Cerbo filesystem (/opt/victronenergy from upstream c7ca5a8, empty /data)
# and stub svc/dbus/mount/logger commands. Never touches a real Cerbo.
# Usage: ./test-kit.sh <path to an export of upstream c7ca5a8>
set -eu
KIT=$(cd "$(dirname "$0")" && pwd)
BASE=${1:?export of dbus-systemcalc-py c7ca5a8}
T=$(mktemp -d "${TMPDIR:-/tmp}/dvcc-kit.XXXXXX")
trap 'rm -rf "$T"' EXIT
mk_root() {
	rm -rf "$T/opt" "$T/data" "$T/stub"
	mkdir -p "$T/opt/victronenergy/dbus-systemcalc-py/delegates" "$T/data" "$T/stub" "$T/proc"
	cp "$BASE/dbus_systemcalc.py" "$T/opt/victronenergy/dbus-systemcalc-py/"
	cp "$BASE/delegates/dvcc.py" "$BASE/delegates/multi.py" "$T/opt/victronenergy/dbus-systemcalc-py/delegates/"
	printf 'v3.80~33\nVictron Energy\n20260617111915\n' > "$T/opt/victronenergy/version"
	for c in svc mount logger; do printf '#!/bin/sh\necho "[stub %s] $*" >> /data/stub.log\n' "$c" > "$T/stub/$c"; done
	printf '#!/bin/sh\necho "[stub dbus] $*" >> /data/stub.log\n' > "$T/stub/dbus"
	chmod +x "$T/stub/"*
}
run() {
	bwrap --unshare-user --uid 0 --gid 0 --ro-bind /usr /usr --ro-bind /etc /etc \
		--symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
		--bind "$T/opt" /opt --bind "$T/data" /data --ro-bind "$KIT" /kit \
		--ro-bind "$T/stub" /stub --proc /proc --dev /dev --tmpfs /tmp \
		--setenv PATH /stub:/usr/bin --chdir /kit sh -c "$*"
}
pass=0; failn=0
check() { if [ "$1" = "$2" ]; then pass=$((pass+1)); echo "ok   - $3"; else failn=$((failn+1)); echo "FAIL - $3 (got '$1', want '$2')"; fi; }

mk_root
run './install.sh --restart >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 64 "install refuses without --reason"
run './install.sh --reason T-1 >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 0 "install on pinned original image"
check "$(sha256sum "$T/opt/victronenergy/dbus-systemcalc-py/delegates/dvcc.py" | cut -c1-16)" 76ad3b7010cba557 "patched dvcc.py in place"
check "$(grep -c dvcc-mca-hook "$T/data/rc.local")" 1 "boot hook installed once"
run './install.sh --reason T-1 >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 0 "install is idempotent"
check "$(grep -c dvcc-mca-hook "$T/data/rc.local")" 1 "boot hook still once"
run '/data/dvcc-mca/kit/reapply.sh >/dev/null 2>&1 & sleep 0; true'
run './restore.sh --reason T-2 >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 64 "restore refuses without inhibit/duplication acknowledgement"
run './restore.sh --reason T-2 --second-charger-inhibited >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 0 "restore with acknowledgement"
check "$(sha256sum "$T/opt/victronenergy/dbus-systemcalc-py/delegates/dvcc.py" | cut -c1-16)" f4467fd5e931bd74 "original dvcc.py restored"
check "$(grep -c dvcc-mca-hook "$T/data/rc.local")" 0 "boot hook removed"
check "$([ -e "$T/opt/victronenergy/dbus-systemcalc-py/delegates/multichargeallocation.py" ] && echo yes || echo no)" no "module removed"

# Firmware update: different Venus build, same files.
mk_root
printf 'v3.90\nVictron Energy\n20270101000000\n' > "$T/opt/victronenergy/version"
run './install.sh --reason T-3 >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 2 "install refuses unknown Venus version"
check "$(sha256sum "$T/opt/victronenergy/dbus-systemcalc-py/delegates/dvcc.py" | cut -c1-16)" f4467fd5e931bd74 "unknown image left untouched"
check "$(cut -d' ' -f1 "$T/data/dvcc-mca/status")" refused "refusal recorded in status"

# Modified dvcc.py on the pinned image.
mk_root
echo '# local edit' >> "$T/opt/victronenergy/dbus-systemcalc-py/delegates/dvcc.py"
run './install.sh --reason T-4 >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 2 "install refuses modified dvcc.py"

# Boot re-apply after a firmware update to an unknown image does nothing.
mk_root
run './install.sh --reason T-5 >/dev/null 2>&1'
cp "$BASE/delegates/dvcc.py" "$T/opt/victronenergy/dbus-systemcalc-py/delegates/dvcc.py"
rm "$T/opt/victronenergy/dbus-systemcalc-py/delegates/multichargeallocation.py"
printf 'v3.90\nVictron Energy\n20270101000000\n' > "$T/opt/victronenergy/version"
run 'sed "s/^sleep 30/:/" /data/dvcc-mca/kit/reapply.sh > /tmp/r.sh && cp /data/dvcc-mca/kit/pins.sh /tmp/ && cp -r /data/dvcc-mca/kit/payload /tmp/ && sh /tmp/r.sh >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 2 "boot re-apply refuses unknown image"
check "$(sha256sum "$T/opt/victronenergy/dbus-systemcalc-py/delegates/dvcc.py" | cut -c1-16)" f4467fd5e931bd74 "unknown image not patched at boot"

# Boot re-apply on the same pinned image after rootfs reset.
printf 'v3.80~33\nVictron Energy\n20260617111915\n' > "$T/opt/victronenergy/version"
run 'sh /tmp/r.sh >/dev/null 2>&1; true'
run 'sed "s/^sleep 30/:/" /data/dvcc-mca/kit/reapply.sh > /tmp/r.sh && cp /data/dvcc-mca/kit/pins.sh /tmp/ && cp -r /data/dvcc-mca/kit/payload /tmp/ && sh /tmp/r.sh >/dev/null 2>&1' && rc=0 || rc=$?
check "$rc" 0 "boot re-apply on pinned image"
check "$(sha256sum "$T/opt/victronenergy/dbus-systemcalc-py/delegates/dvcc.py" | cut -c1-16)" 76ad3b7010cba557 "re-applied at boot"
check "$(grep -c 'stub svc' "$T/data/stub.log")" 1 "systemcalc restarted once by re-apply"

echo "kit tests: $pass passed, $failn failed"
[ $failn = 0 ]
