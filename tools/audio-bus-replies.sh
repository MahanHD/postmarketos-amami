#!/bin/sh
# Run as root on a fresh boot. Every bus manager message and its reply status during two playbacks (kprobes, no rebuild).
# tx: user messages the NGD sends. rx: h1 = MC of the reply, tid, st = status byte (0x20 bit = success).
T=/sys/kernel/tracing; R=/sys/kernel/debug/regmap/217:a0:0:0/registers
rd() { grep -E '^0?(34|60|61|80|81):' $R | tr '\n' ' '; }
pkill -STOP -x pulseaudio; pkill -STOP -x pipewire; pkill -STOP -x wireplumber
lsmod | grep -q snd_soc_wcd9320 && echo "NOT FIRST: codec already loaded"
echo 0 > $T/tracing_on; echo > $T/trace; echo > $T/kprobe_events
echo 'p:stx qcom_slim_ngd_xfer_msg mt=+1(%r1):u8 mc=+2(%r1):x8 la=+7(%r1):x8 n=+2(+8(%r1)):u8 w0=+0(+8(+8(%r1))):x32 w1=+4(+8(+8(%r1))):x32' >> $T/kprobe_events || exit 1
echo 'p:srx slim_msg_response h0=-4(%r1):x8 h1=-3(%r1):x8 tid=%r2:u8 len=%r3:u8 st=+0(%r1):x8 st1=+1(%r1):x8' >> $T/kprobe_events || exit 1
echo 'mt != 0 || mc < 0x60' > $T/events/kprobes/stx/filter
echo 1 > $T/events/kprobes/enable; echo 1 > $T/tracing_on
modprobe snd-soc-wcd9320
for i in $(seq 40); do [ -e /proc/asound/card0 ] && break; sleep 0.5; done; sleep 1
for c in "SLIMBUS_0_RX Audio Mixer MultiMedia1=1" "SLIM RX1 MUX=AIF1_PB" "SLIM RX2 MUX=AIF1_PB" "RX1 MIX1 INP1=RX1" "RX2 MIX1 INP1=RX2" "RX1 INTERP=RX1 MIX2" "CLASS_H_DSM MUX=DSM_HPHL_RX1" "HPHL DAC Switch=1" "HPHL Volume=70%"; do amixer -q -c 0 cset name="${c%%=*}" "${c#*=}"; done
echo "before: $(rd)"
for v in 1 2; do
  echo "== playback $v" > $T/trace_marker
  timeout 2 speaker-test -D hw:0,0 -c 2 -r 48000 -F S16_LE -t sine >/dev/null 2>&1 &
  sleep 1.4; echo "$v: $(rd)"; wait; sleep 6.5
done
echo 0 > $T/tracing_on
grep -E 'stx|srx|playback' $T/trace | grep -v 'h1=0x\(24\|64\)' | sed 's/^.*\] [^ ]* *//; s/([^)]*) *//' | head -80
echo "register-read replies skipped: $(grep -c 'h1=0x\(24\|64\)' $T/trace)"
dmesg | grep -E 'overflow|TX timed' | tail -4
echo 0 > $T/events/kprobes/enable; echo > $T/kprobe_events; echo 1 > $T/tracing_on
pkill -CONT -x pulseaudio; pkill -CONT -x pipewire; pkill -CONT -x wireplumber
