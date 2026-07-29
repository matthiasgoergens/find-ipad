# find-ipad

A tiny macOS BLE proximity scanner for finding a lost Apple device (an iPad
mini, as it happens) by walking around with a MacBook and watching/hearing the
Bluetooth signal strength get warmer or colder.

## Build

```
swiftc -O find-ipad-scan.swift -o find-ipad-scan
```

## Use

1. **List mode** — survey what's around:

   ```
   ./find-ipad-scan
   ```

   A live table of nearby Apple BLE devices, sorted by signal strength
   (RSSI, higher/less negative = closer). Devices on your own Apple ID may
   show their real name. Rows marked `◀ FindMy beacon` are devices
   advertising Find My offline-finding frames — prime candidates for a
   sleeping/lost device. Rows that follow you as you walk (your phone,
   your watch) are not the target; the target's signal changes with *its*
   position, not yours.

2. **Track mode** — Geiger-counter for one device:

   ```
   ./find-ipad-scan --track <first-8-chars-of-ID>
   ```

   Beeps faster and louder as you get closer, and prints a timestamped
   scrolling log (RSSI, signal bar, warmer/colder trend) so you can read
   back the trail if the beeping misleads you.

Options: `--all` (include non-Apple devices), `--min-rssi <n>`,
`--timeout <s>` (auto-exit, for testing).

## Notes

- First run prompts for Bluetooth permission (System Settings → Privacy &
  Security → Bluetooth). Run it from Terminal.app/iTerm — a shell that can
  show the prompt.
- The device IDs shown are macOS-assigned UUIDs for the (rotating) BLE
  address; they change every ~15 minutes, so re-pick the target from list
  mode if the signal vanishes for good.
- Rough RSSI intuition indoors: −40 ≈ same cushion, −55 ≈ same room,
  −70 ≈ next room, −85 and below ≈ far away or through walls. Your body
  blocks 2.4 GHz:
  rotating on the spot and seeing the signal drop when your back faces a
  direction is itself a direction hint.
