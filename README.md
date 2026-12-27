# ISDT Charger

A small Mac app that shows what your ISDT **A8 Air** charger is doing, over Bluetooth. No phone, account or internet connection.

It is **read-only**: it never sends a charge setting, so it can't restart a slot or clear its counters.

![The app showing eight slots, four of them fully charged](docs/screenshot.png)

## What it does

- Shows all 8 slots: phase, percent, voltage, current, mAh and time. Click a slot for chemistry, resistance, errors, the stored program and graphs of the charge so far.
- Graphs voltage, current and mAh added, and keeps a history of past charges.
- Warns about a possibly weak cell: much higher internal resistance than the other cells in the charger. It is a rough hint, and a dirty contact reads high too.
- Notifies you when a slot is fully charged, when all cells are done, and when a slot has an error.
- Lists the ISDT devices in range in a sidebar you can hide, each with a Connect button. Hover a device to see its details.
- Keeps watching when the window is closed. The Mac must be awake and near the charger.

It connects to one charger at a time, and a charger accepts one app at a time, so disconnect the phone app first.

The history only covers what the app saw: nothing is recorded while it is closed or the Mac is asleep.

## Tested on

One A8 Air (hardware 1.0, firmware 2.2), with an Apple silicon Mac on macOS 27. Other ISDT models are not supported. Intel Macs are untested.

## Build

Needs macOS 15 or later and Xcode (built with Xcode 27).

```sh
./build.sh           # run the tests and build into build/
./build.sh install   # also copy to /Applications
```

The app is signed ad hoc, not notarised, so build it on the Mac you will use it on. Allow Bluetooth and notifications when macOS asks.

The charge history, the last reading and a short connection log are kept in `~/Library/Application Support/ISDT Charger/`.

## Other projects

If you want to change charge settings, or you have an A4 Air or C4 Air, look at these:

- [pnuding/isdt-air-control](https://github.com/pnuding/isdt-air-control): a fuller native Mac app.
- [DittelHome/ISDT-Charge-Utility](https://github.com/DittelHome/ISDT-Charge-Utility): Windows and Linux.
- [mtheli/isdt_air_ble](https://github.com/mtheli/isdt_air_ble): Home Assistant integration, used as a reference for the Bluetooth protocol.

## Disclaimer

Not affiliated with or endorsed by ISDT. Provided as is, without warranty. Check your cells and charger yourself; don't rely on this app for safety.

## Licence

[MIT](LICENSE)
