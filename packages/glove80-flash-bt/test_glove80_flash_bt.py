import asyncio
import json
from types import SimpleNamespace

import pytest

import glove80_flash_bt as flasher

# Each half's Bluetooth address as the left half reports it, and its `AdaDFU`
# address one higher
LH_BT, RH_BT = "C0:FF:EE:C0:FF:EE", "DE:AD:BE:EF:CA:FE"
LH, RH = "C0:FF:EE:C0:FF:EF", "DE:AD:BE:EF:CA:FF"
BOTH = {"lh": LH, "rh": RH}


class FakeRadio:
    """Halves in Bluetooth DFU mode, which the reset op code takes back out"""

    def __init__(self):
        self.waiting = set()
        self.resets = []

    async def scan(self, timeout):
        # The left half is also there as a keyboard, which isn't in it
        return [SimpleNamespace(name="AdaDFU", address=a) for a in sorted(self.waiting)] + [
            SimpleNamespace(name="Glove80", address=LH_BT)
        ]

    def client(self, target):
        radio = self

        class Client:
            async def __aenter__(self):
                return self

            async def __aexit__(self, *exc):
                return False

            async def write_gatt_char(self, uuid, data, response):
                radio.resets.append((target.address, uuid, data))
                radio.waiting.discard(target.address)

        return Client()


class FakeRawHid:
    def __init__(self, *reports):
        self.reports = list(reports)
        self.written = []

    def write(self, data):
        self.written.append(bytes(data))
        return len(data)

    def read(self, size, timeout_ms):
        return list(self.reports.pop(0)) if self.reports else []

    def close(self):
        pass


def reply(*entries, count=None):
    """An answer to the address query with `(target, address)` entries"""
    body = b"".join(bytes([target]) + bytes.fromhex(address.replace(":", "")) for target, address in entries)
    count = len(entries) if count is None else count
    return (flasher.ADDRESSES_MAGIC + bytes([count]) + body).ljust(flasher.RAW_HID_REPORT_SIZE, b"\x00")


@pytest.fixture(autouse=True)
def no_keyboard(monkeypatch):
    """Fails any test that would reach the real keyboard, which builds on macOS
    can, unless it fakes what it uses"""

    def unfaked(name):
        def fail(*args, **kwargs):
            pytest.fail(f"{name} would reach the real keyboard")

        return fail

    monkeypatch.setattr(flasher, "hid", SimpleNamespace(enumerate=unfaked("hid.enumerate"), device=unfaked("hid.device")))
    for name in ("scan_for_devices", "BleakClient", "perform_dfu"):
        monkeypatch.setattr(flasher, name, unfaked(name))


@pytest.fixture
def radio(monkeypatch):
    radio = FakeRadio()
    monkeypatch.setattr(flasher, "scan_for_devices", radio.scan)
    monkeypatch.setattr(flasher, "BleakClient", radio.client)
    return radio


@pytest.fixture
def raw_hid(monkeypatch):
    def connect(*reports):
        device = FakeRawHid(*reports)
        monkeypatch.setattr(flasher, "open_raw_hid", lambda: device)
        return device

    return connect


@pytest.fixture(autouse=True)
def state(monkeypatch, tmp_path):
    monkeypatch.setattr(flasher, "ADDRESSES", tmp_path / "addresses.json")
    return tmp_path / "addresses.json"


def test_crc8_is_crc8_smbus_like_the_firmware():
    # CRC-8/SMBUS's check value, the same parameters `bluetooth_dfu_raw_hid.c` uses
    assert flasher.crc8(b"123456789") == 0xF4


def test_dfu_address_adds_one_to_the_lowest_byte_only():
    assert flasher.dfu_address(bytes.fromhex("C0FFEEC0FFEE")) == LH
    assert flasher.dfu_address(bytes.fromhex("DEADBEEFCAFF")) == "DE:AD:BE:EF:CA:00"


def test_dfu_request_is_the_packet_the_firmware_expects(raw_hid):
    device = raw_hid()
    assert flasher.request_dfu(0x00)
    packet = b"G80BTDFU\x00"
    assert device.written == [b"\x00" + (packet + bytes([flasher.crc8(packet)])).ljust(32, b"\x00")]


def test_dfu_request_without_the_left_half(monkeypatch):
    monkeypatch.setattr(flasher, "open_raw_hid", lambda: None)
    assert not flasher.request_dfu(0xFF)


def test_reported_addresses_are_the_halves_dfu_addresses(raw_hid):
    device = raw_hid(reply((0xFF, LH_BT), (0x00, RH_BT)))
    assert flasher.reported_addresses() == BOTH
    packet = b"G80ADDRS\x00"
    assert device.written == [b"\x00" + (packet + bytes([flasher.crc8(packet)])).ljust(32, b"\x00")]


def test_reported_addresses_skip_other_reports(raw_hid):
    # e.g. zmk-hid-viz's layer state report
    raw_hid(bytes([0xFF, 0x04]).ljust(32, b"\x00"), reply((0xFF, LH_BT)))
    assert flasher.reported_addresses() == {"lh": LH}


def test_reported_addresses_skip_unknown_entries(raw_hid):
    raw_hid(reply((0x05, RH_BT), (0xFF, LH_BT)))
    assert flasher.reported_addresses() == {"lh": LH}


def test_reported_addresses_without_an_answer(raw_hid):
    raw_hid()
    assert flasher.reported_addresses() == {}


def test_reported_addresses_are_cached_with_the_ones_not_reported(raw_hid, state):
    state.write_text(json.dumps({"rh": RH}))
    # The right half isn't connected to the left half, e.g. in Bluetooth DFU mode
    raw_hid(reply((0xFF, LH_BT)))
    assert flasher.load_addresses() == BOTH
    assert json.loads(state.read_text()) == BOTH


def test_nothing_is_cached_without_an_answer(monkeypatch, state):
    monkeypatch.setattr(flasher, "open_raw_hid", lambda: None)
    assert flasher.load_addresses() == {}
    assert not state.exists()


@pytest.mark.parametrize(
    "half, address, addresses, answer, problem",
    [
        ("rh", RH, BOTH, None, None),
        ("rh", LH, BOTH, None, "is the left half, not the right half"),
        ("lh", RH, {"rh": RH}, None, "is the right half, not the left half"),
        ("rh", "AA:BB:CC:DD:EE:FF", BOTH, None, "isn't the right half, which is " + RH),
        ("rh", RH, {}, "y", None),
        ("rh", RH, {}, "n", "Not flashing"),
        ("rh", RH, {}, EOFError, "Not flashing"),
    ],
)
def test_check_address(monkeypatch, half, address, addresses, answer, problem):
    def prompt(text):
        if answer is None:
            pytest.fail("shouldn't need to ask")
        if answer is EOFError:
            raise EOFError
        return answer

    monkeypatch.setattr("builtins.input", prompt)
    result = flasher.check_address(half, address, addresses)
    if problem is None:
        assert result is None
    else:
        assert problem in result


def test_finds_the_half_by_address_when_both_are_waiting(radio):
    radio.waiting = {LH, RH}
    target = asyncio.run(flasher.find_dfu_target(1, "rh", BOTH))
    assert target.address == RH


def test_ignores_other_halves_while_waiting(radio, capsys):
    radio.waiting = {LH, "AA:BB:CC:DD:EE:FF"}
    assert asyncio.run(flasher.find_dfu_target(0.05, "rh", BOTH)) is None
    out = capsys.readouterr().out
    assert out.count("Ignoring AdaDFU (" + LH + "), the left half") == 1
    assert out.count("Ignoring AdaDFU (AA:BB:CC:DD:EE:FF), not a known half") == 1


def test_cant_tell_halves_apart_without_addresses(radio):
    radio.waiting = {LH, RH}
    with pytest.raises(SystemExit, match="can't tell which is the right half"):
        asyncio.run(flasher.find_dfu_target(1, "rh", {}))


def test_refuses_and_takes_back_out_the_wrong_half(monkeypatch, radio):
    # Only the left half's address is known, and only it is waiting
    radio.waiting = {LH}
    monkeypatch.setattr(flasher, "request_dfu", lambda target: False)
    with pytest.raises(SystemExit, match="is the left half, not the right half, took it back out"):
        asyncio.run(flasher.flash("rh", {"lh": LH}, dry_run=False))
    assert [address for address, _, _ in radio.resets] == [LH]
    assert radio.resets[0][1:] == (flasher.DFU_CONTROL_POINT, bytes([flasher.OP_SYS_RESET]))
    assert not radio.waiting


def test_finds_a_half_already_waiting_without_the_left_half(monkeypatch, radio):
    # e.g. after an interrupted run, when the left half can't be asked
    radio.waiting = {LH}
    monkeypatch.setattr(flasher, "request_dfu", lambda target: False)
    monkeypatch.setattr(flasher, "find_dfu_target", lambda *args: pytest.fail("asked for keys"))
    asyncio.run(flasher.flash("lh", BOTH, dry_run=True))
    assert [address for address, _, _ in radio.resets] == [LH]


def test_takes_back_out_waiting_halves_when_the_wanted_one_never_comes(monkeypatch, radio):
    radio.waiting = {LH}
    monkeypatch.setattr(flasher, "request_dfu", lambda target: True)

    async def never(timeout, half, addresses):
        return None

    monkeypatch.setattr(flasher, "find_dfu_target", never)
    with pytest.raises(SystemExit, match="The right half wasn't in Bluetooth DFU mode"):
        asyncio.run(flasher.flash("rh", BOTH, dry_run=False))
    assert not radio.waiting


def test_dry_run_takes_the_half_back_out_instead_of_flashing(monkeypatch, radio):
    radio.waiting = {RH}
    monkeypatch.setattr(flasher, "request_dfu", lambda target: True)
    asyncio.run(flasher.flash("rh", BOTH, dry_run=True))
    assert [address for address, _, _ in radio.resets] == [RH]
    assert not radio.waiting


@pytest.mark.parametrize("half", ["rh", "lh"])
def test_each_half_is_flashed_with_its_own_package(monkeypatch, radio, half):
    radio.waiting = {LH, RH}
    monkeypatch.setattr(flasher, "request_dfu", lambda target: True)
    flashed = []

    async def perform_dfu(package, target, **kwargs):
        flashed.append((package, target.address))

    monkeypatch.setattr(flasher, "perform_dfu", perform_dfu)
    asyncio.run(flasher.flash(half, BOTH, dry_run=False))
    assert flashed == [(f"{flasher.FIRMWARE}/glove80_{half}.zip", BOTH[half])]
    assert not radio.resets


def flash_from_the_command_line(monkeypatch, *args):
    monkeypatch.setattr("sys.argv", ["glove80-flash-bt", *args])
    monkeypatch.setattr(flasher, "load_addresses", lambda: BOTH)
    monkeypatch.setattr(flasher, "awaiting_update", False)
    with pytest.raises(SystemExit) as exit:
        flasher.main()
    return exit.value.code


def test_ctrl_c_before_the_transfer_takes_halves_back_out(monkeypatch, radio):
    radio.waiting = {RH}
    monkeypatch.setattr(flasher, "request_dfu", lambda target: True)

    async def interrupted(timeout, half, addresses):
        raise KeyboardInterrupt

    monkeypatch.setattr(flasher, "find_dfu_target", interrupted)
    assert flash_from_the_command_line(monkeypatch, "rh") == 130
    assert [address for address, _, _ in radio.resets] == [RH]
    assert not radio.waiting


def test_ctrl_c_during_the_transfer_leaves_the_half_alone(monkeypatch, radio):
    # Its firmware is being replaced, so it needs the update finished instead
    radio.waiting = {RH}
    monkeypatch.setattr(flasher, "request_dfu", lambda target: True)

    async def interrupted(package, target, **kwargs):
        raise KeyboardInterrupt

    monkeypatch.setattr(flasher, "perform_dfu", interrupted)
    assert flash_from_the_command_line(monkeypatch, "rh") == 130
    assert not radio.resets
    assert radio.waiting == {RH}


def test_a_run_reads_addresses_then_flashes_the_right_half_first(monkeypatch):
    # Asking for the left half first would cut the right half off from the computer
    events = []

    def load_addresses():
        events.append("addresses")
        return BOTH

    async def flash(half, addresses, dry_run):
        events.append(half)

    monkeypatch.setattr(flasher, "load_addresses", load_addresses)
    monkeypatch.setattr(flasher, "flash", flash)
    asyncio.run(flasher.run(["lh", "rh"], dry_run=False))
    assert events == ["addresses", "rh", "lh"]
