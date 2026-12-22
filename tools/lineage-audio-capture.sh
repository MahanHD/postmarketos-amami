#!/bin/bash
# Record how downstream starts an audio stream, on LineageOS 18.1 (kernel 3.4), over adb.
# It wipes nothing and writes no codec register. LineageOS itself does need userdata.
#
#   lineage-audio-capture.sh bootimg LINEAGE_BOOT.img OUT.img
#       Adds SLIMbus/codec debug from power-on and an 8 MB kernel log to the command
#       line. Boot LineageOS from OUT.img, or the codec's own bring-up is not recorded.
#   lineage-audio-capture.sh run [OUTDIR]
#       The session: speaker, headphones, microphone. About ten minutes.
#
# Each path is recorded twice, because every poll is itself SLIMbus traffic:
#   messages  no polling; every message sent and received, every codec write in order
#   poll      no message log; the interface device's port registers, changes only
# Both land in one kernel log next to "AMAMI" marker lines. "AMAMI sweep" lines show
# how often the registers were really read.
#
# This file also runs on the phone (mksh), called with "device": no bashisms there.

DEBUG_FILES="slimbus.c slim-msm.c slim-msm-ngd.c"
CODEC_DEBUG="file wcd9xxx-slimslave.c +p;file wcd9320.c +p;func wcd9xxx_write +p"
W=/data/local/tmp/amami
D=/sys/kernel/debug
PEEK=$D/wcd9310_slimbus_interface_device/peek   # its name for every wcd9xxx
KMSG=/dev/kmsg
ASOUND=/proc/asound/card0
PLAYER=org.lineageos.eleven
TONE=/sdcard/Music/amami-tone.wav

mark() { echo "AMAMI $*" > $KMSG; }
peek() { echo "$1" > $PEEK && read -r v < $PEEK || v=ERR; }
die() { echo "FAILED: $*" >&2; exit 1; }

poll() {
	n=0
	while [ -e $W/polling ]; do
		for r in $(cat $W/poll-regs); do
			peek $r
			eval "old=\$r$r"
			[ "$v" = "$old" ] && continue
			mark "ifd $r $old->$v"
			eval "r$r=\$v"
		done
		n=$((n + 1))
		mark "sweep $n"
	done
}

ifd_dump() { for r in $(cat $W/all-regs); do peek $r; echo "$r: $v"; done; }

debug() {   # +p or -p for the message log; the codec's own is always on
	for f in $DEBUG_FILES; do echo "file $f $1" > $D/dynamic_debug/control; done
	echo "$CODEC_DEBUG" | tr ';' '\n' | while read -r q; do
		echo "$q" > $D/dynamic_debug/control
	done
}

ipc_logs() {   # reading empties them
	for f in $D/ipc_logging/*slim*/log; do echo "== $f"; timeout 5 cat $f; done
}

# The poller ends by itself: on the phone, killing it sometimes took this shell down too.
start_poll() { : > $W/polling; poll & pid=$!; }
stop_poll() { rm -f $W/polling; wait $pid; pid=; }

running() { grep -q RUNNING $ASOUND/pcm*$1/sub*/status; }
wait_closed() {   # goes on after a minute: a stream the HAL never closes must not end the session
	i=0
	while grep -qv closed $ASOUND/pcm*/sub*/status; do
		i=$((i + 1)); [ $i = 50 ] && echo ">>> Stop all sound and recording on the phone."
		[ $i -gt 300 ] && { echo "WARNING: still open:"; grep -v closed $ASOUND/pcm*/sub*/status; return; }
		sleep 0.2
	done
}
no_ids() { sed -E 's/((serialno|imei|phoneid)=)[^ ]*/\1X/g'; }

device_check() {
	[ "$(id -u)" = 0 ] || die "not root: enable Rooted debugging in Developer options"
	[ -e $D/dynamic_debug/control ] || mount -t debugfs none $D
	[ -e $PEEK ] || die "no $PEEK: the codec did not come up"
	# Known from docs/golden-reference: proves peek reads the codec, not a stale byte.
	for c in 0x01=0x21 0x20=0x4d 0x21=0x47; do
		peek ${c%=*}; [ "$v" = "${c#*=}" ] || die "peek ${c%=*} gave $v, expected ${c#*=}"
	done
	debug +p
	grep 'slim-msm\.c.*=p' $D/dynamic_debug/control > /dev/null || die "dynamic debug did not switch on"
	grep 'wcd9xxx_write.*=p' $D/dynamic_debug/control > /dev/null || die "codec write debug did not switch on"
	mark check $$; dmesg | grep -q "AMAMI check $$\$" || die "cannot write to the kernel log"
	mark message-check $$; peek 0x20
	sleep 1; dmesg | sed -n "/AMAMI message-check $$\$/,\$p" | grep -q "BAM TX buf" || die "SLIMbus messages are not logged"
	echo "checks passed"
}

device_boot() {
	mkdir -p $W/boot
	dmesg | no_ids > $W/boot/dmesg.txt
	no_ids < /proc/cmdline > $W/boot/cmdline.txt
	uname -a > $W/boot/uname.txt
	ipc_logs > $W/boot/ipc.txt 2>&1
	for f in $(find /sys/devices -name debug_mask | grep slim); do echo 9 > $f; done   # clamps to debug
	tinymix > $W/boot/tinymix.txt
	cat $D/asoc/*/*/codec_reg > $W/boot/codec_reg.txt
	ifd_dump > $W/boot/ifd.txt
	grep -q ddebug_query /proc/cmdline || { echo "NOBOOTLOG"; return; }
	head -c 4000 $W/boot/dmesg.txt | grep -q '\[    0\.' || echo "WARNING: the start of the boot log is gone"
	grep -q "BAM TX buf" $W/boot/dmesg.txt || echo "WARNING: no SLIMbus messages in the boot log"
}

snapshot() {
	for f in $ASOUND/pcm*/sub*/hw_params $ASOUND/pcm*/sub*/status; do echo "== $f"; cat $f; done > $1/pcm.txt
	tinymix > $1/tinymix.txt
	cat $D/asoc/*/*/codec_reg > $1/codec_reg.txt
	cat $D/gpio > $1/gpio.txt
	cat $D/clk/enabled_clocks > $1/clocks.txt
	ifd_dump > $1/ifd.txt
}

device_run() {
	path=$1; mode=$2; o=$W/$path-$mode; dir=p; pid=
	[ $path = mic ] && dir=c
	mkdir -p $o
	wait_closed
	if [ $mode = messages ]; then debug +p; else debug -p; fi
	ipc_logs > /dev/null 2>&1
	mark "begin $path $mode $$"   # the pid keeps a repeated run apart from the first
	trap 'rm -f $W/polling; am force-stop $PLAYER' EXIT
	[ $mode = poll ] && start_poll
	sleep 2
	mark start
	if [ $path = mic ]; then
		echo ">>> Start recording in the Recorder app now."
	else
		am start -a android.intent.action.VIEW -p $PLAYER -t audio/x-wav -d file://$TONE > $o/am.txt 2>&1
	fi
	i=0
	until running $dir; do
		i=$((i + 1))
		[ $i = 50 ] && [ $path != mic ] && echo ">>> Nothing is playing. Start any music on the phone by hand."
		[ $i -gt 900 ] && die "no $path stream started"
		sleep 0.1
	done
	mark running
	sleep 4
	if [ $mode = poll ]; then
		# peek is one shared byte, so the poller must not run during the full dump
		stop_poll
		mark snapshot
		snapshot $o 2> $o/errors.txt
		running $dir || echo "WARNING: the stream ended before the snapshot did"
		start_poll
		sleep 2
	fi
	mark stop
	if [ $path = mic ]; then echo ">>> Stop the recording now."; else am force-stop $PLAYER; fi
	wait_closed
	sleep 3
	[ -n "$pid" ] && stop_poll
	mark end
	dmesg | sed -n "/AMAMI begin $path $mode $$\$/,\$p" > $o/dmesg.txt
	ipc_logs > $o/ipc.txt 2>&1

	grep -q "AMAMI end" $o/dmesg.txt || die "the kernel log overflowed during this run"
	if [ $mode = messages ]; then
		n=$(sed -n '/AMAMI start/,/AMAMI running/p' $o/dmesg.txt | grep -c "BAM TX buf")
		[ $n -gt 0 ] || die "no SLIMbus messages between start and running"
		echo "$path: $n message words sent while starting"
	else
		n=$(sed -n '/AMAMI start/,/AMAMI running/p' $o/dmesg.txt | grep -c "AMAMI sweep")
		[ $n -gt 0 ] || die "no register sweep between start and running"
		echo "$path: $n sweeps while starting"
	fi
}

if [ "$1" = device ]; then
	shift; c=$1; shift
	device_$c "$@"
	exit
fi

# ---- laptop side ----

bootimg() {
	python3 - "$1" "$2" "log_buf_len=8M ddebug_query=\"$(printf 'file %s +p;' $DEBUG_FILES)$CODEC_DEBUG\"" <<'PY'
import sys
src, dst, extra = sys.argv[1:]
b = bytearray(open(src, "rb").read())
if b[:8] != b"ANDROID!":
    sys.exit("%s is not an Android boot image" % src)
old = bytes(b[64:576]).split(b"\0")[0]
if b"ddebug_query" in old:
    sys.exit("already patched")
new = old + b" " + extra.encode()
if len(new) >= 512:
    sys.exit("command line is %d bytes; the header holds 511" % len(new))
b[64:576] = new.ljust(512, b"\0")   # the header's id does not cover the command line
open(dst, "xb").write(b)
print(new.decode())
PY
}

on_phone() { adb shell sh $W/capture.sh device "$@" < /dev/null; }

run() {
	set -e
	out=${1:-lineage-audio-$(date +%Y%m%d-%H%M)}
	mkdir "$out"
	adb root; sleep 2; timeout 60 adb wait-for-device || die "no phone on adb: enable USB debugging"
	adb shell "mkdir -p $W /sdcard/Music"
	adb push "$0" $W/capture.sh

	# The five registers that show the fault here are read again after every eight others.
	python3 - "$out" <<'PY'
import math, struct, sys, wave
out = sys.argv[1]
key = [0x34, 0x60, 0x61, 0x80, 0x81]
rest = [r for a, b in ((0x30, 0x3c), (0x60, 0x80), (0x80, 0xa0)) for r in range(a, b) if r not in key]
regs = []
for i in range(0, len(rest), 8):
    regs += key + rest[i:i + 8]
# 0x100 and 0x180 up are the ports' channel maps, which the golden reference lacks
full = [*range(0xc0), *range(0x100, 0x140), *range(0x180, 0x1c0)]
for name, l in (("poll-regs", regs), ("all-regs", full)):
    open(f"{out}/{name}", "w").write("".join("0x%02x\n" % r for r in l))
with wave.open(f"{out}/amami-tone.wav", "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
    one = b"".join(struct.pack("<hh", *[int(8000 * math.sin(2 * math.pi * i / 48))] * 2) for i in range(48))
    w.writeframes(one * 1000 * 60)
PY
	adb push "$out/poll-regs" "$out/all-regs" $W/
	adb push "$out/amami-tone.wav" $TONE
	rm "$out/amami-tone.wav"

	on_phone boot | tee "$out/boot-messages.txt"
	adb pull $W/boot "$out/"
	if grep -q NOBOOTLOG "$out/boot-messages.txt" && [ -z "$NO_BOOT_LOG" ]; then
		die "LineageOS was not booted from the patched image (see bootimg). NO_BOOT_LOG=1 goes on without."
	fi
	on_phone check
	adb shell "pm grant $PLAYER android.permission.READ_EXTERNAL_STORAGE; svc power stayon usb; input keyevent WAKEUP; wm dismiss-keyguard; cmd media_session volume --stream 3 --set 10" || true

	for path in speaker headphones mic; do
		case $path in
		speaker) ask="Unlock the phone, unplug any headphones." ;;
		headphones) ask="Plug in headphones." ;;
		mic) ask="Unplug headphones and open the Recorder app (do not record yet)." ;;
		esac
		read -r -p "$ask Enter to go on, s to skip: " a
		[ "$a" = s ] && continue
		for mode in messages poll; do
			echo "== $path, $mode"
			until on_phone run $path $mode; do
				read -r -p "That run failed. Enter to repeat it, s to skip: " a
				[ "$a" = s ] && break
			done
			adb pull $W/$path-$mode "$out/" || echo "WARNING: nothing pulled for $path $mode"
		done
	done
	echo "Empty files, if any:"; find "$out" -type f -empty
	echo "Saved in $out. Read it before wiping LineageOS."
}

case $1 in
bootimg) [ $# = 3 ] || die "bootimg LINEAGE_BOOT.img OUT.img"; bootimg "$2" "$3" ;;
run) run "$2" ;;
*) sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 1 ;;
esac
