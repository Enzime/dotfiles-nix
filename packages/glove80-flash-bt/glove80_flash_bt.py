#!/usr/bin/env python3
import argparse
import asyncio
import json
import os
import sys
import time
from pathlib import Path

import hid
from bleak import BleakClient
from bleak.exc import BleakError
from nrf_ota import DFUError, DeviceNotFoundError, perform_dfu, scan_for_devices

# Replaced with the firmware's store path when built
FIRMWARE = "@firmware@"
# Each half's name, its keys for `&bt_dfu`, and its target for
# `bluetooth_dfu_raw_hid.c`: the left half itself, or the right half as the
# left half's first peripheral
SIDES = {"lh": ("left", "Magic + Tab", 0xFF), "rh": ("right", "Magic + \\", 0x00)}
# The bootloader's Bluetooth DFU mode advertises this name on both halves,
# which are told apart by address
DFU_NAME = "AdaDFU"
# The legacy DFU control point and its "reset" op code, which reboots a half
# back into its firmware as long as no update has started
DFU_CONTROL_POINT = "00001531-1212-efde-1523-785feabcd123"
OP_SYS_RESET = 0x06

# The halves' `AdaDFU` addresses, from the Bluetooth addresses the left half
# reports, kept for when it can't as a half in Bluetooth DFU mode can't report
# its own. Needed as the packages can't tell the halves apart, unlike the UF2s
ADDRESSES = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "glove80-flash-bt/addresses.json"

# zmk-raw-hid's defaults, on the left half over USB or Bluetooth
VENDOR_ID, PRODUCT_ID = 0x16C0, 0x27DB
RAW_HID_USAGE_PAGE, RAW_HID_USAGE = 0xFF60, 0x61
RAW_HID_REPORT_SIZE = 32
# See `bluetooth_dfu_raw_hid.c`
DFU_MAGIC = b"G80BTDFU"
ADDRESSES_MAGIC = b"G80ADDRS"
HALVES_BY_TARGET = {target: half for half, (_, _, target) in SIDES.items()}


def crc8(data):
    crc = 0
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = ((crc << 1) ^ 0x07) & 0xFF if crc & 0x80 else (crc << 1) & 0xFF
    return crc


def open_raw_hid():
    interfaces = [
        d for d in hid.enumerate(VENDOR_ID, PRODUCT_ID)
        if d["usage_page"] == RAW_HID_USAGE_PAGE and d["usage"] == RAW_HID_USAGE
    ]
    if not interfaces:
        return None
    device = hid.device()
    device.open_path(interfaces[0]["path"])
    return device


def send(device, magic, arg):
    packet = magic + bytes([arg])
    packet += bytes([crc8(packet)])
    # Prefixed with the report ID, which zmk-raw-hid doesn't use
    device.write(b"\x00" + packet.ljust(RAW_HID_REPORT_SIZE, b"\x00"))


def request_dfu(target):
    """Asks the left half to put `target` into Bluetooth DFU mode, returns whether it was asked"""
    device = open_raw_hid()
    if device is None:
        return False
    try:
        # The result isn't checked as the left half can reboot before
        # acknowledging it, and `AdaDFU` showing up is what counts
        send(device, DFU_MAGIC, target)
    finally:
        device.close()
    return True


def dfu_address(octets):
    """The bootloader advertises with the chip's Bluetooth address with one added to its lowest byte"""
    octets = bytearray(octets)
    octets[-1] = (octets[-1] + 1) & 0xFF
    return ":".join(f"{octet:02X}" for octet in octets)


def reported_addresses():
    """Asks the left half for the Bluetooth addresses of the halves it can, returns their `AdaDFU` addresses"""
    device = open_raw_hid()
    if device is None:
        return {}
    try:
        send(device, ADDRESSES_MAGIC, 0)
        deadline = time.monotonic() + 2
        # Reads wait for the rest of the time, so only another module's report
        # arriving first means waiting again
        while (remaining := deadline - time.monotonic()) > 0:
            report = bytes(device.read(RAW_HID_REPORT_SIZE, int(remaining * 1000)))
            if not report:
                break
            if report.startswith(ADDRESSES_MAGIC):
                entries = report[len(ADDRESSES_MAGIC) + 1:]
                count = report[len(ADDRESSES_MAGIC)]
                # The padding of a reply claiming more entries than it has would
                # otherwise be the right half at address zero
                return {
                    HALVES_BY_TARGET[entry[0]]: dfu_address(entry[1:])
                    for entry in (entries[i * 7:(i + 1) * 7] for i in range(count))
                    if len(entry) == 7 and entry[0] in HALVES_BY_TARGET and any(entry[1:])
                }
    except (OSError, ValueError):
        pass
    finally:
        device.close()
    return {}


async def waiting_halves(timeout=2):
    """The devices in Bluetooth DFU mode by address, from one scan"""
    return {d.address.upper(): d for d in await scan_for_devices(timeout=timeout) if d.name == DFU_NAME}


async def find_dfu_target(timeout, half, addresses):
    """Waits for `half` to be in Bluetooth DFU mode, or any one half if its address isn't known"""
    side = SIDES[half][0]
    expected = addresses.get(half)
    names = {address: SIDES[other][0] for other, address in addresses.items()}
    ignored = set()
    deadline = asyncio.get_running_loop().time() + timeout
    while asyncio.get_running_loop().time() < deadline:
        waiting = await waiting_halves()
        if expected is None:
            if len(waiting) > 1:
                sys.exit(f"Found {len(waiting)} halves in Bluetooth DFU mode and can't tell which is the {side} half, switch all but one off and on")
            if waiting:
                return next(iter(waiting.values()))
            continue
        if expected in waiting:
            return waiting[expected]
        for address in waiting.keys() - ignored:
            name = f"the {names[address]} half" if address in names else "not a known half"
            print(f"  Ignoring {DFU_NAME} ({address}), {name}, while waiting for the {side} half ({expected})")
            ignored.add(address)
    return None


async def leave_dfu_mode(target):
    """Reboots a half in Bluetooth DFU mode back into its firmware, returns whether it did"""
    try:
        async with BleakClient(target) as client:
            await client.write_gatt_char(DFU_CONTROL_POINT, bytes([OP_SYS_RESET]), response=True)
    except (BleakError, OSError, EOFError, asyncio.TimeoutError):
        # The bootloader can reboot before acknowledging the write
        pass
    # The other half can still be in Bluetooth DFU mode
    for _ in range(2):
        if target.address.upper() not in await waiting_halves():
            return True
    return False


async def leave_all_dfu_mode():
    """Takes every half in Bluetooth DFU mode back out of it"""
    # Long enough to see a half that's still rebooting into it
    for address, target in (await waiting_halves(timeout=6)).items():
        if await leave_dfu_mode(target):
            print(f"Took {DFU_NAME} ({address}) back out of Bluetooth DFU mode")
        else:
            print(f"Couldn't take {DFU_NAME} ({address}) back out of Bluetooth DFU mode, switch it off and on")


def load_addresses():
    try:
        addresses = json.loads(ADDRESSES.read_text())
    except FileNotFoundError:
        addresses = {}
    reported = reported_addresses()
    if reported:
        print("Bluetooth DFU addresses reported by the left half: " + ", ".join(f"{SIDES[half][0]} {address}" for half, address in sorted(reported.items())))
    if any(addresses.get(half) != address for half, address in reported.items()):
        addresses.update(reported)
        ADDRESSES.parent.mkdir(parents=True, exist_ok=True)
        ADDRESSES.write_text(json.dumps(addresses, indent=2) + "\n")
    return addresses


def check_address(half, address, addresses):
    """Returns why `address` isn't `half`'s, or None if it can be

    The half was found by its own address when that's known, so this only
    needs to catch the other half, and ask when this half's isn't known"""
    side = SIDES[half][0]
    other = "lh" if half == "rh" else "rh"
    if addresses.get(other) == address:
        return f"{DFU_NAME} ({address}) is the {SIDES[other][0]} half, not the {side} half"
    if half not in addresses:
        try:
            answer = input(f"Can't tell which half {DFU_NAME} ({address}) is, flash the {side} half's firmware to it? [y/N] ")
        except EOFError:
            answer = ""
        if answer.strip().lower() != "y":
            return f"Not flashing {DFU_NAME} ({address})"
    return None


last_percent = None
# From asking for a half until its update starts, after which taking it back
# out of Bluetooth DFU mode would leave it without firmware
awaiting_update = False


def print_progress(percent):
    # Called for every packet, so only print when the whole percent changes
    global last_percent
    if int(percent) != last_percent:
        last_percent = int(percent)
        print(f"\r  {last_percent:3d}%", end="", flush=True)


async def flash(half, addresses, dry_run):
    global awaiting_update
    side, keys, raw_hid_target = SIDES[half]
    awaiting_update = True
    target = None
    if request_dfu(raw_hid_target):
        print(f"Asked the {side} half to go into Bluetooth DFU mode...")
        target = await find_dfu_target(20, half, addresses)
    elif half in addresses:
        # It can already be in it, e.g. when the left half can't be asked
        # because it's in it too
        target = (await waiting_halves()).get(addresses[half])
    if target is None:
        print(f"Press {keys} to put the {side} half into Bluetooth DFU mode...")
        target = await find_dfu_target(60, half, addresses)
    if target is None:
        # Nothing more is flashed, so any half that is in it would be stuck
        awaiting_update = False
        await leave_all_dfu_mode()
        sys.exit(f"The {side} half wasn't in Bluetooth DFU mode after 60 s")
    problem = check_address(half, target.address.upper(), addresses)
    if problem is not None:
        awaiting_update = False
        if await leave_dfu_mode(target):
            sys.exit(f"{problem}, took it back out of Bluetooth DFU mode")
        sys.exit(f"{problem}, switch it off and on to take it out of Bluetooth DFU mode")
    awaiting_update = False
    if dry_run:
        if await leave_dfu_mode(target):
            print(f"Found {DFU_NAME} ({target.address}), would flash the {side} half with glove80_{half}.zip, took it back out of Bluetooth DFU mode")
            return
        sys.exit(f"Found {DFU_NAME} ({target.address}), would flash the {side} half, switch it off and on to take it out of Bluetooth DFU mode")
    print(f"Found {DFU_NAME} ({target.address}), flashing the {side} half")
    try:
        await perform_dfu(
            f"{FIRMWARE}/glove80_{half}.zip",
            target,
            on_progress=print_progress,
            on_log=lambda message: print(f"  {message}"),
        )
    except (DFUError, DeviceNotFoundError) as exc:
        sys.exit(
            f"\nFailed to flash the {side} half: {exc}\n"
            f"If it doesn't start up again, flash it over USB with `glove80-flash {half}`"
        )
    print(f"\nFlashed the {side} half")


async def run(halves, dry_run):
    # Before either half leaves the split link for Bluetooth DFU mode
    addresses = load_addresses()
    # The right half first as the left half is the one connected to the computer
    for half in ("rh", "lh"):
        if half in halves:
            await flash(half, addresses, dry_run)


def main():
    parser = argparse.ArgumentParser(description="Flashes the Glove80's halves over Bluetooth, right half first")
    parser.add_argument("halves", nargs="*", choices=sorted(SIDES), default=["lh", "rh"], help="defaults to both")
    parser.add_argument("--dry-run", action="store_true", help="find and check each half, but take it back out of Bluetooth DFU mode instead of flashing it")
    args = parser.parse_args()

    try:
        asyncio.run(run(args.halves, args.dry_run))
    except KeyboardInterrupt:
        if awaiting_update:
            print("\nInterrupted before flashing, taking the halves in Bluetooth DFU mode back out of it...")
            asyncio.run(leave_all_dfu_mode())
        sys.exit(130)


if __name__ == "__main__":
    main()
