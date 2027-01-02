#!/system/bin/sh
DEVICE="$(getprop ro.product.device 2>/dev/null || true)"
ui_print "- Redmi Pad SE (xun) Evolution X 9.2 Bluetooth Audio Fix"
ui_print "- Detected device: ${DEVICE:-unknown}"
if [ -n "$DEVICE" ] && [ "$DEVICE" != "xun" ]; then
  ui_print "! Warning: This module targets Xiaomi Redmi Pad SE (xun)."
fi
ui_print "- Restoring hal_audio_sysbta SELinux policy via sepolicy.rule"
ui_print "- Reboot to apply the fix."
