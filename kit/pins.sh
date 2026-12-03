# DVCC multi-VE.Bus allocation: version pins (sourced by the scripts).
# Pins are exact. See ../README.md for the supported firmware.
#
# A pin set names one exact Venus image + systemcalc build. The scripts act
# only when every original file hash matches a pin set, or every installed
# file already matches that set's patched hash. Anything else is refused.

SC_DIR=/opt/victronenergy/dbus-systemcalc-py
SC_SERVICE=/service/dbus-systemcalc-py
STATE_DIR=/data/dvcc-mca
MCA_VERSION=1

# Pin set: Venus v3.80~33 (build 20260617111915), dbus-systemcalc-py 2.255,
# upstream commit c7ca5a8721c4ba3a97c4364caf1128c400c65bd4. Original hashes
# taken from a GX device running that image and verified equal to the
# upstream commit.
PIN_NAME='v3.80~33-systemcalc-2.255'
PIN_VENUS_VERSION='v3.80~33'
PIN_VENUS_BUILD='20260617111915'
PIN_SC_VERSION='2.255'
PIN_ORIG_DVCC=f4467fd5e931bd7473725203f4ad1d5de3ed11f8f84c5dca65db48280240aa7a
PIN_ORIG_MULTI=1f6d507ada4b8c956ede705df61cd0b77ced718926bce421cf1d5c208d5aa147
PIN_ORIG_MAIN=22cee041266b7468579262d204a11fcc31e41d7285a36305f62c60c548e8ef56
PIN_NEW_DVCC=76ad3b7010cba55781c7ae3dfb6194805ec7cfaf590c4ae129bc63a73b9f6752
PIN_NEW_MCA=48eb26aa9158e3c487bb86602032a4277fc00b7a53d88904795b16f31d232ba0

sha() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
log() { echo "dvcc-mca: $*"; logger -t dvcc-mca "$*" 2>/dev/null || true; }
die() { log "REFUSED: $*"; mkdir -p "$STATE_DIR" && echo "refused $(date -u +%FT%TZ) $*" > "$STATE_DIR/status"; exit 2; }

venus_version() { sed -n 1p /opt/victronenergy/version 2>/dev/null; }
venus_build() { sed -n 3p /opt/victronenergy/version 2>/dev/null; }
sc_version() { sed -n "s/^softwareVersion = '\(.*\)'$/\1/p" "$SC_DIR/dbus_systemcalc.py" 2>/dev/null; }

# Prints: original | patched | unknown
installed_state() {
	d=$(sha "$SC_DIR/delegates/dvcc.py"); m=$(sha "$SC_DIR/delegates/multi.py")
	n=$(sha "$SC_DIR/dbus_systemcalc.py"); a=$(sha "$SC_DIR/delegates/multichargeallocation.py")
	[ "$(venus_version)" = "$PIN_VENUS_VERSION" ] && [ "$(venus_build)" = "$PIN_VENUS_BUILD" ] \
		&& [ "$(sc_version)" = "$PIN_SC_VERSION" ] && [ "$m" = "$PIN_ORIG_MULTI" ] \
		&& [ "$n" = "$PIN_ORIG_MAIN" ] || { echo unknown; return; }
	if [ "$d" = "$PIN_ORIG_DVCC" ] && [ -z "$a" ]; then echo original
	elif [ "$d" = "$PIN_NEW_DVCC" ] && [ "$a" = "$PIN_NEW_MCA" ]; then echo patched
	else echo unknown; fi
}
