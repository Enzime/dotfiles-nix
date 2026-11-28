{ inputs, ... }:
{
  perSystem =
    {
      self',
      inputs',
      pkgs,
      lib,
      ...
    }:
    let
      inherit (inputs'.zmk-nix.legacyPackages) fetchZephyrDeps buildSplitKeyboard;

      # Kconfig settings, mostly from MoErgo's Glove80 board defconfigs that
      # upstream ZMK lacks, each rendered to `<name>.conf` which ZMK applies to
      # the `<name>` board or to every board in the `<name>` board directory
      kconfig = {
        glove80 = {
          ZMK_KEYBOARD_NAME = "Glove80";
          # Keep the LED power rail off until underglow is turned on
          ZMK_EXT_POWER_START = false;
        };
        glove80_lh = {
          # Allow re-pairing an already paired host without clearing its bond first
          BT_SMP_ALLOW_UNAUTH_OVERWRITE = true;
          # `BT_SMP_ALLOW_UNAUTH_OVERWRITE` implies this
          ZMK_BLE_PASSKEY_ENTRY = false;
          # Needed for the right half's battery level in the RGB status display
          ZMK_SPLIT_BLE_CENTRAL_BATTERY_LEVEL_FETCHING = true;
          ZMK_USB_BOOT = true;
          # Needed for Caps/Num/Scroll Lock in the RGB status display
          ZMK_HID_INDICATORS = true;
          # A vendor HID interface over USB and Bluetooth, which `glove80-flash-bt`
          # uses to put either half into Bluetooth DFU mode. What zmk-raw-hid's
          # `raw_hid_adapter` shield sets, and only the central half can have it
          RAW_HID = true;
          USB_HID_DEVICE_COUNT = 2;
        };
      };

      # Rendered the way Kconfig writes `.config` so each line can be checked there
      renderKconfig = lib.mapAttrsToList (
        name: value:
        if value == true then
          "CONFIG_${name}=y"
        else if value == false then
          "# CONFIG_${name} is not set"
        else if builtins.isInt value then
          "CONFIG_${name}=${toString value}"
        else if builtins.match "0x[0-9a-fA-F]+" value != null then
          "CONFIG_${name}=${value}"
        else
          "CONFIG_${name}=${builtins.toJSON value}"
      );

      kconfigFiles = lib.mapAttrs (
        name: settings: pkgs.writeText "${name}.conf" (lib.concatLines (renderKconfig settings))
      ) kconfig;

      # The ZMK config in `config/`, and a ZMK module in the root that zmk-nix
      # builds with as it has a `zephyr/module.yml`
      src = pkgs.runCommand "glove80-zmk-config" { } ''
        cp -r --no-preserve=mode ${../../files/glove80} $out
        ${lib.concatLines (
          lib.mapAttrsToList (name: file: "cp ${file} $out/config/${name}.conf") kconfigFiles
        )}
      '';

      # MoErgo's RGB underglow status indicator (`&rgb_ug RGB_STATUS`) and
      # `CONFIG_ZMK_EXT_POWER_START` aren't in upstream ZMK, and our own patch
      # pulses chosen LEDs on both halves while the status is shown
      zmk = pkgs.applyPatches {
        name = "zmk-glove80";
        src = inputs.zmk;

        patches = [
          (pkgs.fetchpatch {
            name = "rgb-underglow-refresh-more-frequently.patch";
            url = "https://github.com/moergo-sc/zmk/commit/9a46aa96c7271751fe5a991ca08627137361654e.patch";
            hash = "sha256-ImbKZff2Y4WAzNQMeziz6o6kwcECJYnWlXgyLOuKnQo=";
          })
          (pkgs.fetchpatch {
            name = "rgb-underglow-status-support.patch";
            url = "https://github.com/moergo-sc/zmk/commit/8019ec71f0f3839608a94dc0aef97be0c574d093.patch";
            # Conflicts with upstream renaming the endpoints API, fixed up in `postPatch`
            excludes = [
              "app/include/zmk/endpoints.h"
              "app/src/endpoints.c"
            ];
            hash = "sha256-ovHV5vhAXVATzpy3fFJw8CM8tY3bnRpdCDEmVnJOIqw=";
          })
          (pkgs.fetchpatch {
            name = "ext-power-start-kconfig.patch";
            url = "https://github.com/moergo-sc/zmk/commit/2ae391312db3c5232724ad09eff787db03a00ab6.patch";
            hash = "sha256-h+xsZ+01iija/5QB3frb3qG4W8XYKS0jFR5gMPt0X6Q=";
          })
          (pkgs.fetchpatch {
            name = "rgb-underglow-battery-level-comparisons.patch";
            url = "https://github.com/moergo-sc/zmk/commit/27ef15aa49d80001123cb5975b74a0e7c9ecc238.patch";
            hash = "sha256-NDGUOxOjSiIeqEnS82FqKPJyw1QF+0h25vobVRi/dGw=";
          })
          (pkgs.fetchpatch {
            name = "split-battery-level-absent-transport.patch";
            url = "https://github.com/moergo-sc/zmk/commit/2f73a230e2fc7b2bd64a9736181e87bf54338131.patch";
            hash = "sha256-D5067We3Q81aAB1cDsxxqiQqejO4r2grmXG8gC6XjkI=";
          })
          ../../files/zmk-rgb-underglow-status-pulse.patch
        ];

        # Only light the fallback LED when a transport other than the preferred
        # one is in use, upstream's selected endpoint is `ZMK_TRANSPORT_NONE`
        # when nothing is connected
        postPatch = ''
          substituteInPlace app/src/rgb_underglow.c \
            --replace-fail 'zmk_endpoints_selected()' 'zmk_endpoint_get_selected()' \
            --replace-fail '!zmk_endpoints_preferred_transport_is_active()' \
              'active_endpoint.transport != ZMK_TRANSPORT_NONE && active_endpoint.transport != zmk_endpoint_get_preferred_transport()'
        '';
      };

      lock = lib.importJSON ../../flake.lock;
      zephyrLock = lock.nodes.${lock.nodes.root.inputs.zephyr};

      # Copied by content so they only change when the manifests do, rather than
      # on every bump of `inputs.zmk` or `inputs.zephyr`
      copyManifest =
        name: path: builtins.toFile name (builtins.unsafeDiscardStringContext (builtins.readFile path));
      zmkManifest = copyManifest "zmk-west.yml" "${inputs.zmk}/app/west.yml";
      zephyrManifest = copyManifest "zephyr-west.yml" "${inputs.zephyr}/west.yml";

      # Resolves the same Zephyr modules as ZMK's own `app/west.yml`, but without
      # west fetching ZMK and Zephyr which come from the flake inputs instead
      generateModulesManifest = ''
        wanted=$(yq '.manifest.projects[] | select(.name == "zephyr") | .revision' ${zmkManifest})
        if [ "$wanted" != ${lib.escapeShellArg zephyrLock.original.ref} ]; then
          echo "ZMK's app/west.yml wants Zephyr '$wanted' but inputs.zephyr tracks '${zephyrLock.original.ref}', update inputs.zephyr.url in flake.nix" >&2
          exit 1
        fi

        mkdir -p $out/manifest

        # `self` is relative to the original repos
        yq 'del(.manifest.self) | del(.manifest.projects[] | select(.name == "zephyr"))' \
          ${zmkManifest} > $out/manifest/zmk.yml
        yq 'del(.manifest.self)' ${zephyrManifest} > $out/manifest/zephyr.yml

        # ZMK's projects are imported first so its pins (e.g. `hal_stm32`) win
        # over Zephyr's, then Zephyr's modules filtered like ZMK imports them
        yq '{
          "manifest": {
            "group-filter": .manifest.group-filter,
            "self": {
              "import": [
                "zmk.yml",
                {
                  "file": "zephyr.yml",
                  "name-blocklist": (.manifest.projects[] | select(.name == "zephyr") | .import.name-blocklist)
                }
              ]
            }
          }
        }' ${zmkManifest} > $out/manifest/west.yml
      '';

      modulesManifest = pkgs.runCommand "glove80-west-modules-manifest" {
        nativeBuildInputs = [ pkgs.yq-go ];
      } generateModulesManifest;

      zephyrModulesHash = "sha256-R5z5Wj4YPnErbj9jEssP2AjAING/mgWO82qE0pLQOxU=";

      zephyrModules = fetchZephyrDeps {
        # Changes whenever the modules to fetch do, so a stale `hash` fails the
        # build instead of silently reusing the previously fetched modules
        name = "glove80-zephyr-modules-${
          builtins.substring 0 12 (builtins.hashString "sha256" generateModulesManifest)
        }";
        src = modulesManifest;
        westRoot = "manifest";
        hash = zephyrModulesHash;
      };

      # `west build` is one of Zephyr's west commands, so Zephyr has to be a project
      buildManifest =
        pkgs.runCommand "glove80-west-build-manifest"
          {
            nativeBuildInputs = [ pkgs.yq-go ];
          }
          ''
            cp -r --no-preserve=mode ${modulesManifest}/manifest $out
            yq -i '.manifest.projects = [{
              "name": "zephyr",
              "url": "https://github.com/${zephyrLock.original.owner}/${zephyrLock.original.repo}",
              "revision": "${inputs.zephyr.rev}",
              "west-commands": "scripts/west-commands.yml"
            }]' $out/west.yml
          '';

      # Packages firmware for the bootloader's Bluetooth DFU. Nordic's licence
      # is unfree, and `ecdsa` is only used to sign packages, which the
      # bootloader doesn't check, and is marked insecure (CVE-2024-23342)
      adafruit-nrfutil =
        (import inputs.nixpkgs {
          inherit (pkgs.stdenv.hostPlatform) system;
          config.allowUnfreePredicate = pkg: lib.getName pkg == "adafruit-nrfutil";
        }).adafruit-nrfutil.overridePythonAttrs
          (old: {
            dependencies = builtins.filter (dep: (dep.pname or null) != "ecdsa") old.dependencies;
            pythonRemoveDeps = [ "ecdsa" ];
            # Most of the tests cover signing
            doCheck = false;
          });
    in
    {
      # Each half's bootloader only writes the UF2 blocks with its own family ID,
      # so like MoErgo's builds one file with both halves can flash either half
      packages.glove80-firmware =
        (buildSplitKeyboard {
          name = "glove80-firmware";
          inherit src;
          westDeps = zephyrModules;
          zephyrDepsHash = zephyrModulesHash;

          board = "glove80_%PART%";
          parts = [
            "lh"
            "rh"
          ];

          # zmk-nix reads the version from Zephyr's `.git` which flake inputs lack
          dontAddZephyrVersion = true;
          extraCmakeFlags = [ "-DBUILD_VERSION=${inputs.zephyr.rev}" ];

          preConfigure = ''
            cp -r --no-preserve=mode ${zmk} zmk
            cp -r --no-preserve=mode ${inputs.zephyr} zephyr
            cp -r --no-preserve=mode ${buildManifest} manifest

            # Overrides zmk-nix's `ZMK_EXTRA_MODULES`, which only has our module
            westBuildFlagsArray+=("-DZMK_EXTRA_MODULES=$zmkModuleRoot;${inputs.zmk-raw-hid}")
          '';

          # For the Bluetooth DFU packages
          postInstall = ''
            cp zephyr/zmk.hex $out/
          '';

          # Kconfig only warns when a setting can't take effect (e.g. an unmet
          # dependency), so check every rendered line made it into `.config`
          postConfigure = ''
            board=$(sed -n 's|^CONFIG_BOARD_TARGET="\([^/"]*\).*|\1|p' zephyr/.config)
            ${lib.concatLines (
              lib.mapAttrsToList (name: file: ''
                if [ ${name} = glove80 ] || [ ${name} = "$board" ]; then
                  while IFS= read -r line; do
                    if ! grep -qxF -- "$line" zephyr/.config; then
                      symbol=$(sed 's/^# //; s/[= ].*//' <<< "$line")
                      actual=$(grep -E "^(# )?$symbol[= ]" zephyr/.config || echo "absent")
                      echo "${name}.conf: expected '$line' but zephyr/.config has '$actual'" >&2
                      kconfigMismatch=1
                    fi
                  done < ${file}
                fi
              '') kconfigFiles
            )}
            if [ -n "''${kconfigMismatch-}" ]; then
              exit 1
            fi
          '';
        }).overrideAttrs
          (old: {
            nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
              adafruit-nrfutil
              pkgs.strip-nondeterminism
            ];
            buildCommand = old.buildCommand + ''
              cat "$lh"/zmk.uf2 "$rh"/zmk.uf2 > $out/glove80.uf2

              # Unlike the UF2s, Bluetooth DFU packages can't tell which half
              # they're for, so one per half. The bootloader only accepts the
              # Adafruit device type and the application doesn't use the
              # SoftDevice so any is fine
              for part in $parts; do
                adafruit-nrfutil dfu genpkg \
                  --dev-type 0x0052 \
                  --sd-req 0xFFFE \
                  --application "''${!part}"/zmk.hex \
                  $out/glove80_"$part".zip
              done
              strip-nondeterminism $out/*.zip
            '';
          });

      packages.glove80-flash =
        if pkgs.stdenv.hostPlatform.isDarwin then
          pkgs.writeShellApplication {
            name = "glove80-flash";
            text = ''
              if [ $# -eq 0 ]; then
                set -- lh rh
              fi

              declare -A requested=()
              for half in "$@"; do
                case "$half" in
                  lh | rh) requested[$half]=1 ;;
                  *)
                    echo "Unknown half '$half', expected 'lh' or 'rh'" >&2
                    exit 1
                    ;;
                esac
              done

              # MoErgo recommends the right half first as the left half is the one
              # connected to the computer
              for half in rh lh; do
                if [ -z "''${requested[$half]-}" ]; then
                  continue
                fi

                case "$half" in
                  lh) side=left ;;
                  rh) side=right ;;
                esac

                volume="/Volumes/GLV80''${half^^}BOOT"

                echo "Put the $side half into bootloader mode and connect it over USB..."
                until [ -d "$volume" ]; do sleep 1; done

                # macOS' `cp` as `-X` skips extended attributes which the bootloader's
                # FAT volume would otherwise get as `._` files
                if ! /bin/cp -X ${self'.packages.glove80-firmware}/glove80.uf2 "$volume"/; then
                  # The half can reboot before macOS finishes the copy, failing it
                  # even though the firmware was written
                  for _ in {1..5}; do
                    if [ ! -d "$volume" ]; then break; fi
                    sleep 1
                  done
                  if [ -d "$volume" ]; then
                    echo "Failed to copy the firmware to the $side half" >&2
                    exit 1
                  fi
                fi

                # The half reboots once the firmware has been written
                until [ ! -d "$volume" ]; do sleep 1; done
                echo "Flashed the $side half"
              done
            '';
          }
        else
          inputs'.zmk-nix.packages.flash.override { firmware = self'.packages.glove80-firmware; };

      packages.glove80-flash-bt =
        pkgs.writers.writePython3Bin "glove80-flash-bt"
          {
            libraries = [
              pkgs.python3Packages.hidapi
              pkgs.python3Packages.nrf-ota
            ];
            flakeIgnore = [ "E501" ];
          }
          ''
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

            FIRMWARE = "${self'.packages.glove80-firmware}"
            # Each half's name, its keys for `&bt_dfu`, and its target for
            # `bluetooth_dfu_raw_hid.c`: the left half itself, or the right half
            # as the left half's first peripheral
            SIDES = {"lh": ("left", "Magic + Tab", 0xFF), "rh": ("right", "Magic + \\", 0x00)}
            # The bootloader's Bluetooth DFU mode advertises this name on both halves,
            # which are told apart by address
            DFU_NAME = "AdaDFU"
            # The legacy DFU control point and its "reset" op code, which reboots a
            # half back into its firmware as long as no update has started
            DFU_CONTROL_POINT = "00001531-1212-efde-1523-785feabcd123"
            OP_SYS_RESET = 0x06

            # The halves' `AdaDFU` addresses, from the Bluetooth addresses the left
            # half reports, kept for when it can't as a half in Bluetooth DFU mode
            # can't report its own. Needed as the packages can't tell the halves
            # apart, unlike the UF2s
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
                    while (remaining := deadline - time.monotonic()) > 0:
                        report = bytes(device.read(RAW_HID_REPORT_SIZE, int(remaining * 1000)))
                        if report.startswith(ADDRESSES_MAGIC):
                            entries = report[len(ADDRESSES_MAGIC) + 1:]
                            count = report[len(ADDRESSES_MAGIC)]
                            return {
                                HALVES_BY_TARGET[entry[0]]: dfu_address(entry[1:])
                                for entry in (entries[i * 7:(i + 1) * 7] for i in range(count))
                                if len(entry) == 7 and entry[0] in HALVES_BY_TARGET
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
                """Returns why `address` isn't `half`'s, or None if it can be"""
                side = SIDES[half][0]
                other = "lh" if half == "rh" else "rh"
                if addresses.get(other) == address:
                    return f"{DFU_NAME} ({address}) is the {SIDES[other][0]} half, not the {side} half"
                if addresses.get(half, address) != address:
                    return f"{DFU_NAME} ({address}) isn't the {side} half, which is {addresses[half]}"
                if half not in addresses:
                    try:
                        answer = input(f"Can't tell which half {DFU_NAME} ({address}) is, flash the {side} half's firmware to it? [y/N] ")
                    except EOFError:
                        answer = ""
                    if answer.strip().lower() != "y":
                        return f"Not flashing {DFU_NAME} ({address})"
                return None


            last_percent = None
            # From asking for a half until its update starts, after which taking
            # it back out of Bluetooth DFU mode would leave it without firmware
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


            async def main(halves, dry_run):
                # Before either half leaves the split link for Bluetooth DFU mode
                addresses = load_addresses()
                # The right half first as the left half is the one connected to
                # the computer
                for half in ("rh", "lh"):
                    if half in halves:
                        await flash(half, addresses, dry_run)


            parser = argparse.ArgumentParser(description="Flashes the Glove80's halves over Bluetooth, right half first")
            parser.add_argument("halves", nargs="*", choices=sorted(SIDES), default=["lh", "rh"], help="defaults to both")
            parser.add_argument("--dry-run", action="store_true", help="find and check each half, but take it back out of Bluetooth DFU mode instead of flashing it")
            args = parser.parse_args()

            try:
                asyncio.run(main(args.halves, args.dry_run))
            except KeyboardInterrupt:
                if awaiting_update:
                    print("\nInterrupted before flashing, taking the halves in Bluetooth DFU mode back out of it...")
                    asyncio.run(leave_all_dfu_mode())
                sys.exit(130)
          '';
    };
}
