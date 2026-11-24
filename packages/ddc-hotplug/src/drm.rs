//! DRM connectors in sysfs and debugfs.

use std::fs;
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

use crate::plan::{EdidCheck, Status, card};
use crate::{Paths, context, echo, read};

fn drm(paths: &Paths) -> PathBuf {
    paths.sys.join("class/drm")
}

/// The connector name without its card, e.g. `DP-1` for `card1-DP-1`.
fn port(connector: &str) -> &str {
    connector
        .split_once('-')
        .map_or(connector, |(_, port)| port)
}

/// Finds the I2C bus number of a connector's DDC/CI.
///
/// DDC/CI answers on the DP AUX I2C adapter, which amdgpu exposes as an
/// i2c-N child of the connector (its `ddc` link is the legacy DDC lines
/// which don't answer for DP), so prefer that and fall back to `ddc`.
pub fn find_bus(paths: &Paths, connector: &str) -> Option<u32> {
    let dir = drm(paths).join(connector);
    let mut children: Vec<PathBuf> = fs::read_dir(&dir)
        .into_iter()
        .flatten()
        .filter_map(|entry| {
            let entry = entry.ok()?;
            entry
                .file_name()
                .as_bytes()
                .starts_with(b"i2c-")
                .then(|| entry.path())
        })
        .collect();
    children.sort();
    children.push(dir.join("ddc"));
    children.iter().find_map(|adapter| {
        let adapter = fs::canonicalize(adapter).ok()?;
        let name = adapter.file_name()?.to_str()?;
        name.strip_prefix("i2c-")?.parse().ok()
    })
}

// Writing a connector's status reprobes it (status_store() in drm_sysfs.c),
// but the kernel only sends the HOTPLUG=1 uevent compositors listen for
// from its connector polling work (drm_helper_probe_single_connector_modes()
// in drm_probe_helper.c), which amdgpu's display core never starts as it
// relies on HPD, so sway would keep a forced off monitor. Send a synthetic
// uevent for the card instead, which a udev rule turns into a hotplug
// event.
/// Writes `status` to the connector's status and sends its card a hotplug
/// uevent.
pub fn force_status(paths: &Paths, connector: &str, status: Status) -> io::Result<()> {
    let force = || {
        echo(&drm(paths).join(connector).join("status"), status.as_str())?;
        let uuid = read(&paths.proc.join("sys/kernel/random/uuid"))?;
        echo(
            &drm(paths).join(card(connector)).join("uevent"),
            &format!("change {uuid} HOTPLUG=1"),
        )
    };
    force().map_err(context(format!(
        "{connector}: can't force {}",
        status.as_str()
    )))
}

/// amdgpu's debugfs `trigger_hotplug` for the connector, under the PCI
/// device of its card.
pub fn trigger_path(paths: &Paths, connector: &str) -> PathBuf {
    let device = fs::canonicalize(drm(paths).join(card(connector)).join("device"))
        .ok()
        .and_then(|device| device.file_name().map(ToOwned::to_owned))
        .unwrap_or_default();
    paths
        .debugfs
        .join("dri")
        .join(device)
        .join(port(connector))
        .join("trigger_hotplug")
}

/// Looks at the connector's EDID, for [`crate::plan::System::check_edid`].
pub fn check_edid(paths: &Paths, connector: &str) -> EdidCheck {
    let dir = drm(paths).join(connector);
    let trigger = trigger_path(paths, connector);
    EdidCheck {
        has_edid: fs::read(dir.join("edid")).is_ok_and(|edid| !edid.is_empty()),
        connected: read(&dir.join("status")).is_ok_and(|status| status == "connected"),
        // Root can write any file in debugfs, so `[[ -w ]]` in Bash only
        // ever checked this
        trigger_exists: trigger.exists(),
        trigger,
    }
}

/// Triggers a real detect through amdgpu's debugfs.
pub fn trigger_hotplug(trigger: &Path) -> io::Result<()> {
    echo(trigger, "1")
}
