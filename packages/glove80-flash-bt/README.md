# glove80-flash-bt

`glove80-flash-bt` flashes a [Glove80](https://www.moergo.com/pages/glove80)
over Bluetooth without requiring a cable or any key presses.

```console
$ nix run .#glove80-flash-bt -- --help
usage: glove80-flash-bt [-h] [--dry-run] [{lh,rh} ...]

Flashes the Glove80's halves over Bluetooth, right half first

positional arguments:
  {lh,rh}     defaults to both

options:
  -h, --help  show this help message and exit
  --dry-run   find and check each half, but take it back out of Bluetooth DFU
              mode instead of flashing it
```

To test this without flashing your keyboard, use `--dry-run`, which will put
the specified halves into Bluetooth DFU mode and then restart them to return to
your existing firmware:

```console
$ nix run .#glove80-flash-bt -- --dry-run
Bluetooth DFU addresses reported by the left half: left C0:FF:EE:C0:FF:EF, right DE:AD:BE:EF:CA:FF
Asked the right half to go into Bluetooth DFU mode...
Found AdaDFU (DE:AD:BE:EF:CA:FF), would flash the right half with glove80_rh.zip, took it back out of Bluetooth DFU mode
Asked the left half to go into Bluetooth DFU mode...
Found AdaDFU (C0:FF:EE:C0:FF:EF), would flash the left half with glove80_lh.zip, took it back out of Bluetooth DFU mode
```

By default, `glove80-flash-bt` will flash both halves, but you can pass which
half you want to flash as an argument:

```console
$ nix run .#glove80-flash-bt -- lh
Bluetooth DFU addresses reported by the left half: left C0:FF:EE:C0:FF:EF, right DE:AD:BE:EF:CA:FF
Asked the left half to go into Bluetooth DFU mode...
Found AdaDFU (C0:FF:EE:C0:FF:EF), flashing the left half
  Firmware: zmk.bin (249,844 bytes) — CRC 0x895d ✓
  Device is already in DFU bootloader mode — skipping trigger.
  Connecting to AdaDFU (C0:FF:EE:C0:FF:EF)…
  DFU bootloader version: 0.8
  Sending firmware (249,844 bytes)…

  100%  Transfer-complete response: [16, 3, 1]
  Validate response: [16, 4, 1]
  DFU complete — device is rebooting with new firmware.

Flashed the left half
```

## Background

The Glove80 is a split keyboard running [ZMK](https://zmk.dev/). Only your left
half talks to your computer, over USB or Bluetooth, while your right half only
talks to your left half, over a separate Bluetooth connection.

Each half has a
[bootloader](https://github.com/moergo-sc/Adafruit_nRF52_Bootloader) that can
replace its firmware in one of two ways:

- UF2 mode (over USB): the half shows up as a drive, and it flashes the parts of
  any `.uf2` file you copy onto it that are meant for that half, so a single
  `.uf2` file can hold both halves' firmware.
- Bluetooth DFU (Device Firmware Update) mode, which is Nordic's over-the-air
  update over Bluetooth Low Energy: the half advertises itself as `AdaDFU` and
  accepts a `.zip` update package.

The firmware in this repository adds `&bt_dfu`, which you can bind to a key to
reboot a half into Bluetooth DFU mode. Your left half also accepts commands from
your computer over raw HID, which is a custom HID interface that sits next to
the keyboard's normal one.

## How it works

```mermaid
sequenceDiagram
    participant C as glove80-flash-bt
    participant L as Left Half
    participant R as Right Half
    C->>L: raw HID (USB or BT): get_addresses()
    L-->>C: raw HID: (LH address, RH address)
    C->>L: raw HID: put_into_dfu_mode(RH)
    L->>R: BT: put_into_dfu_mode()
    C->>R: BT DFU: flash(RH address, RH firmware)
    Note over R: reboots, rejoins LH
    C->>L: raw HID: put_into_dfu_mode(LH)
    C->>L: BT DFU: flash(LH address, LH firmware)
    Note over L: reboots, reconnects to the computer
```

1. `glove80-flash-bt` asks your left half for both halves' Bluetooth addresses,
   so it doesn't flash the wrong half, and saves them for when your left half
   can't answer.
2. It asks your left half to put your right half into Bluetooth DFU mode, as
   your right half can only be reached through your left half.
3. It waits for your right half to show up as `AdaDFU` at your right half's
   address, and flashes it.
4. It does the same for your left half.

If something doesn't go to plan:

- If your left half can't be reached, `glove80-flash-bt` asks you to press the
  `&bt_dfu` key on the half it's flashing instead.
- If it doesn't know a half's address yet, it asks you before flashing it.
- If it puts a half into Bluetooth DFU mode but doesn't flash it, because of
  `--dry-run`, `Ctrl` + `C` or it giving up, it resets that half to take it back
  out.

## Context

### Custom Glove80 firmware required

To flash the Glove80 over Bluetooth, the keyboard needs to be in Bluetooth DFU
mode, which is different to UF2 mode. As the default MoErgo firmware does not
have any way of entering this mode, your keyboard needs to be running firmware
with `&bt_dfu`.

### Exiting Bluetooth DFU mode

When the firmware puts a half into UF2 mode, the bootloader restarts it back
into the firmware if USB isn't connected within 3 s, but Bluetooth DFU mode
never times out, so a half stays in it until it's flashed or switched off and
on. That's why `glove80-flash-bt` sends the bootloader's reset command to any
half it puts into Bluetooth DFU mode without flashing, which restarts it back
into its existing firmware.

### Flashing over Bluetooth is flaky

The Glove80's bootloader is based on [Adafruit nRF52 Bootloader
0.6.4](https://github.com/adafruit/Adafruit_nRF52_Bootloader/releases/tag/0.6.4)
(2022), which has a
[bug](https://github.com/adafruit/Adafruit_nRF52_Bootloader/pull/375)
that causes about 1 in 10 Bluetooth flashes to fail, leaving the half being
flashed without any firmware, which can only be recovered by flashing over USB.

Adafruit fixed the bug in
[0.10.0](https://github.com/adafruit/Adafruit_nRF52_Bootloader/releases/tag/0.10.0),
released in 2026, which also added an optional dual-bank mode that keeps the
existing firmware until the new firmware has been received.

### Not using a custom bootloader

As MoErgo hasn't released a newer bootloader, to fix this we would have to run
an untested bootloader, which is quite risky, as the only way to recover a half
with a broken bootloader is with a debug probe wired up inside the case, and
that also voids your warranty.

### Custom ZMK module

To be able to flash your keyboard without pressing any keys, the computer needs
a way of triggering Bluetooth DFU mode on each half, which
[`files/glove80`](../../files/glove80) provides by listening for commands over
raw HID.

### Preventing flashing the wrong half

In UF2 mode, the bootloader only flashes the parts of a `.uf2` file meant for
its half, but in Bluetooth DFU mode it has no way to tell which half the
firmware is for, so nothing prevents flashing the wrong half. Both halves also
advertise as `AdaDFU`, so to tell them apart,
[`files/glove80`](../../files/glove80) reports their Bluetooth addresses over
raw HID, which `glove80-flash-bt` uses to only flash the address it expects.

Since 0.10.0, the Adafruit nRF52 Bootloader can be
[built with a different name](https://github.com/adafruit/Adafruit_nRF52_Bootloader/commit/04d029a5bd9ccc367faee2c8a4d0bac5b886e7ae)
for Bluetooth DFU mode, so with a newer bootloader the halves could advertise
different names.

### Always flashes my firmware

Currently `glove80-flash-bt` is built with a hardcoded firmware, meaning running
it from this repository without passing in your own firmware to
[`package.nix`](package.nix) first will flash your keyboard with my firmware.

## Firmware support

### What `glove80-flash-bt` expects from the firmware

`glove80-flash-bt` talks to your left half over raw HID, so any firmware that
works the way described here will work with it.

Your left half needs a raw HID interface on usage page `0xFF60`, usage `0x61`
(the same usage page and usage as
[QMK's Raw HID](https://docs.qmk.fm/features/rawhid)), under the vendor ID
`0x16C0` and product ID `0x27DB` that ZMK's Glove80 board gives your left half,
both over USB and Bluetooth. Reports are 32 bytes in both directions, without a
report ID.

Every request `glove80-flash-bt` sends has the same layout:

| Bytes | Contents |
|---|---|
| 0–7 | the command, in ASCII |
| 8 | the command's argument |
| 9 | a CRC-8 (polynomial `0x07`, initial value `0x00`) of bytes 0–8 |
| 10–31 | zero |

The command name and the CRC are there so that a report meant for some other
tool never gets mistaken for one of these. There are two commands:

- `G80ADDRS`, with `0x00` as its argument, asks for both halves' Bluetooth
  addresses. Your left half replies with `G80ADDRS` in bytes 0–7 and the number
  of halves in byte 8, followed by 7 bytes for each half: its target (see
  below) and then its Bluetooth address, most significant byte first. Your
  right half is only included while it's connected to your left half, so
  there can be just one.
- `G80BTDFU` puts a half into Bluetooth DFU mode, with the half's target as its
  argument. `0xFF` is your left half itself, and `0x00` is your right half,
  since it's ZMK's first peripheral. There's no reply, because
  `glove80-flash-bt` waits for the half to show up as `AdaDFU` instead. Your
  left half waits 100 ms before rebooting itself, so it can acknowledge the
  request first.

Your firmware puts a half into Bluetooth DFU mode by writing `0xA8` to
`GPREGRET` and rebooting, which is what `&bt_dfu` does. The bootloader then has
to advertise as `AdaDFU` at the half's Bluetooth address with one added to the
last byte (wrapping from `FF` to `00`), and accept the legacy DFU service's
reset command (`0x06`). The Glove80's bootloader already does both.

If anything here is unclear, the comment at the top of
[`bluetooth_dfu_raw_hid.c`](../../files/glove80/src/bluetooth_dfu_raw_hid.c)
is the source of truth.

### Adding it to your firmware

The Glove80 firmware in this repository gets all of this from two modules, and
you can add the same two to your own Glove80 ZMK build:

- [zmk-raw-hid](https://github.com/zzeneg/zmk-raw-hid) adds the raw HID
  interface over USB and Bluetooth.
- [`files/glove80`](../../files/glove80) is this repository's ZMK module, which
  adds `&bt_dfu` and the two commands on top of zmk-raw-hid.

To use them, you'll need to:

- Add zmk-raw-hid to your `west.yml`. `files/glove80` isn't at the root of a
  repository, so west can't add it. Instead, copy its `CMakeLists.txt`,
  `Kconfig`, `dts/`, `src/` and `zephyr/` into the root of your ZMK config
  repository, which ZMK then builds as a module, or point `ZMK_EXTRA_MODULES`
  at it like this repository does in
  [`glove80.nix`](../../modules/flake-parts/glove80.nix).
- Set `CONFIG_RAW_HID=y` and `CONFIG_USB_HID_DEVICE_COUNT=2` for your left half
  only, which is what zmk-raw-hid's `raw_hid_adapter` shield would set for you.
- Add a `&bt_dfu` behavior to your keymap, like the one in
  [`glove80.keymap`](../../files/glove80/config/glove80.keymap). Its node name
  needs to be 8 characters or fewer, so your left half can run it on your right
  half. That's what `G80BTDFU` runs, and when `glove80-flash-bt` can't reach
  your left half, it asks you to press `Magic` + `Tab` or `Magic` + `\`, so
  bind it to those keys too, or change `SIDES` in
  [`glove80_flash_bt.py`](glove80_flash_bt.py).

`glove80-flash-bt` also needs your firmware as Bluetooth DFU packages,
`glove80_lh.zip` and `glove80_rh.zip` in one directory, which
[`glove80.nix`](../../modules/flake-parts/glove80.nix) makes from each half's
`zmk.hex` with `adafruit-nrfutil dfu genpkg --dev-type 0x0052 --sd-req 0xFFFE`.

## References

- [Putting Glove80 into Bootloader for firmware loading](https://docs.moergo.com/glove80-user-guide/customizing-key-layout/#putting-glove80-into-bootloader-for-firmware-loading)
- [Extending the Glove80 electronics](https://docs.moergo.com/glove80-user-guide/appendix-more-customizations/#extending-the-glove80-electronics)
- [MoErgo's ZMK fork](https://github.com/moergo-sc/zmk)
- [`combine_uf2` in MoErgo's ZMK fork](https://github.com/moergo-sc/zmk/blob/ce69e85f585c724142aae37ddf8a7e019ff19e93/default.nix#L20-L26)
- [zmk-nix](https://github.com/lilyinstarlight/zmk-nix)
- [MoErgo's bootloader](https://github.com/moergo-sc/Adafruit_nRF52_Bootloader)
- [UF2 mode timing out in MoErgo's bootloader](https://github.com/moergo-sc/Adafruit_nRF52_Bootloader/blob/db8be9fd6e55fb0b7cd7483003d86bd68ec083da/src/main.c#L336-L346)
- [Bluetooth DFU mode not timing out in MoErgo's bootloader](https://github.com/moergo-sc/Adafruit_nRF52_Bootloader/blob/db8be9fd6e55fb0b7cd7483003d86bd68ec083da/lib/sdk11/components/libraries/bootloader_dfu/bootloader.c#L343-L358)
- [Adafruit nRF52 Bootloader](https://github.com/adafruit/Adafruit_nRF52_Bootloader)
- [Adafruit_nRF52_Bootloader#375](https://github.com/adafruit/Adafruit_nRF52_Bootloader/pull/375)
- [Adafruit nRF52 Bootloader 0.6.4](https://github.com/adafruit/Adafruit_nRF52_Bootloader/releases/tag/0.6.4)
- [Adafruit nRF52 Bootloader 0.10.0](https://github.com/adafruit/Adafruit_nRF52_Bootloader/releases/tag/0.10.0)
- [Overriding `AdaDFU` in the Adafruit nRF52 Bootloader](https://github.com/adafruit/Adafruit_nRF52_Bootloader/commit/04d029a5bd9ccc367faee2c8a4d0bac5b886e7ae)
- [adafruit-nrfutil](https://github.com/adafruit/Adafruit_nRF52_nrfutil)
- [nrf-ota](https://pypi.org/project/nrf-ota/)
- [zmk-raw-hid](https://github.com/zzeneg/zmk-raw-hid)
- [zmk-hid-viz](https://github.com/ovandongen/zmk-hid-viz)
- [moergo-layer-viz](https://github.com/ovandongen/moergo-layer-viz)
- [QMK's Raw HID](https://docs.qmk.fm/features/rawhid)
