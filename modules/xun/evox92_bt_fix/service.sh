#!/system/bin/sh
# Wait for boot completion, then verify sysbta AIDL service is registered.
# If system.bt-audio-hal started before ksud patched sepolicy and failed to
# register IBluetoothAudioProviderFactory/sysbta, restart it once cleanly
# (its init .rc has `onrestart restart audioserver`).

SVC_NAME="android.hardware.bluetooth.audio.IBluetoothAudioProviderFactory/sysbta"

i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 60 ]; do
  sleep 1
  i=$((i + 1))
done

sleep 2

if ! service check "$SVC_NAME" 2>/dev/null | grep -q "found$"; then
  stop system.bt-audio-hal 2>/dev/null || true
  sleep 1
  start system.bt-audio-hal 2>/dev/null || true
fi
