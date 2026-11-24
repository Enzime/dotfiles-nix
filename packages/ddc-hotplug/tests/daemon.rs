//! Drives the real sysfs, debugfs and runtime directory I/O against a fake
//! tree in a temporary directory, with a fake DDC/CI reader.

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use ddc_hotplug::daemon::{self, Daemon};
use ddc_hotplug::ddc::Ddc;
use ddc_hotplug::plan::{FAILURE_LIMIT, Level, MISMATCH_LIMIT};
use ddc_hotplug::{Log, Paths};

const DP1: &str = "card1-DP-1";
const DP3: &str = "card1-DP-3";
const DP1_BUS: u32 = 7;
const DP3_BUS: u32 = 4;
const UUID: &str = "0b2c4f5e-6a7d-4e8f-9a0b-1c2d3e4f5a6b";
const UEVENT: &str = "change 0b2c4f5e-6a7d-4e8f-9a0b-1c2d3e4f5a6b HOTPLUG=1\n";
const PCI: &str = "0000:03:00.0";
const EXPECTED: u8 = 0x0f;
const OTHER: u8 = 0x11;
/// Only whether a connector's EDID is empty matters.
const EDID: &str = "fake EDID";

fn secs(s: u64) -> Duration {
    Duration::from_secs(s)
}

fn ms(ms: u64) -> Duration {
    Duration::from_millis(ms)
}

/// A clock reading each of `times` (in ms) in turn.
fn clock(times: &[u64]) -> impl Fn() -> Duration + '_ {
    let next = Cell::new(0);
    move || {
        let i = next.get();
        next.set(i + 1);
        ms(times[i])
    }
}

/// A fake sysfs, debugfs, procfs and runtime directory, removed on drop.
struct Tree {
    root: PathBuf,
    paths: Paths,
}

impl Tree {
    /// card1 with DP-1 (an i2c-7 child, as amdgpu's DP AUX adapter, which
    /// wins over its `ddc` link to i2c-2) and DP-3 (only a `ddc` link), both
    /// connected with an EDID.
    fn new() -> Self {
        static COUNT: AtomicUsize = AtomicUsize::new(0);
        let root = std::env::temp_dir().join(format!(
            "ddc-hotplug-test-{}-{}",
            std::process::id(),
            COUNT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&root);
        let paths = Paths {
            sys: root.join("sys"),
            debugfs: root.join("debug"),
            proc: root.join("proc"),
            runtime: Some(root.join("run/ddc-hotplug")),
        };
        let tree = Self { root, paths };

        let device = tree.paths.sys.join("devices/pci0000:00").join(PCI);
        tree.write(&device.join("power/control"), "auto\n");
        let card = tree.paths.sys.join("class/drm/card1");
        tree.write(&card.join("uevent"), "");
        symlink(&device, card.join("device")).unwrap();
        for connector in [DP1, DP3] {
            tree.write(&tree.connector(connector).join("status"), "connected\n");
            tree.write(&tree.connector(connector).join("edid"), EDID);
        }
        fs::create_dir(tree.connector(DP1).join(format!("i2c-{DP1_BUS}"))).unwrap();
        for (connector, bus) in [(DP1, 2), (DP3, DP3_BUS)] {
            let ddc = tree.paths.sys.join(format!("bus/i2c/devices/i2c-{bus}"));
            fs::create_dir_all(&ddc).unwrap();
            symlink(&ddc, tree.connector(connector).join("ddc")).unwrap();
        }
        tree.write(
            &tree.paths.proc.join("sys/kernel/random/uuid"),
            &format!("{UUID}\n"),
        );
        fs::create_dir_all(tree.paths.runtime.as_ref().unwrap()).unwrap();
        tree
    }

    fn write(&self, path: &Path, contents: &str) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, contents).unwrap();
    }

    fn read(&self, path: &Path) -> Option<String> {
        fs::read_to_string(path).ok()
    }

    fn connector(&self, connector: &str) -> PathBuf {
        self.paths.sys.join("class/drm").join(connector)
    }

    fn status(&self, connector: &str) -> Option<String> {
        self.read(&self.connector(connector).join("status"))
    }

    fn set_status(&self, connector: &str, status: &str) {
        self.write(&self.connector(connector).join("status"), status);
    }

    /// Like a monitor answering DDC/CI again before it serves its EDID.
    fn lose_edid(&self, connector: &str) {
        self.set_status(connector, "connected\n");
        self.write(&self.connector(connector).join("edid"), "");
    }

    fn uevent(&self) -> Option<String> {
        self.read(&self.paths.sys.join("class/drm/card1/uevent"))
    }

    fn clear_uevent(&self) {
        self.write(&self.paths.sys.join("class/drm/card1/uevent"), "");
    }

    fn control(&self) -> Option<String> {
        self.read(&self.control_path())
    }

    fn saved_path(&self) -> PathBuf {
        self.paths
            .runtime
            .as_ref()
            .unwrap()
            .join("card1.power-control")
    }

    fn saved(&self) -> Option<String> {
        self.read(&self.saved_path())
    }

    /// Pins card1 like a previous run would have.
    fn pinned(&self) {
        self.write(&self.saved_path(), "auto\n");
        self.write(&self.control_path(), "on\n");
    }

    fn trigger(&self, connector: &str) -> PathBuf {
        self.paths
            .debugfs
            .join("dri")
            .join(PCI)
            .join(connector.split_once('-').unwrap().1)
            .join("trigger_hotplug")
    }

    fn control_path(&self) -> PathBuf {
        self.paths
            .sys
            .join("devices/pci0000:00")
            .join(PCI)
            .join("power/control")
    }

    /// Replaces a file with a directory, so writing it fails like a
    /// connector or GPU that has gone away.
    fn break_file(&self, path: &Path) {
        fs::remove_file(path).unwrap();
        fs::create_dir(path).unwrap();
    }

    /// Undoes [`Tree::break_file`].
    fn fix_file(&self, path: &Path, contents: &str) {
        fs::remove_dir(path).unwrap();
        self.write(path, contents);
    }
}

impl Drop for Tree {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

/// A log line with the status of every connector when it was logged.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Line {
    level: Level,
    line: String,
    statuses: Vec<Option<String>>,
}

/// Records log lines, so tests can check what was logged and the order of
/// writes relative to it.
#[derive(Clone)]
struct Journal {
    lines: Rc<RefCell<Vec<Line>>>,
    statuses: Vec<PathBuf>,
}

impl Journal {
    fn new(tree: &Tree) -> Self {
        Self {
            lines: Rc::default(),
            statuses: [DP1, DP3]
                .iter()
                .map(|c| tree.connector(c).join("status"))
                .collect(),
        }
    }

    /// The lines logged since the last call.
    fn take(&self) -> Vec<(Level, String)> {
        self.lines
            .borrow_mut()
            .drain(..)
            .map(|line| (line.level, line.line))
            .collect()
    }

    fn take_lines(&self) -> Vec<Line> {
        self.lines.borrow_mut().drain(..).collect()
    }
}

impl Log for Journal {
    fn log(&mut self, level: Level, line: &str) {
        self.lines.borrow_mut().push(Line {
            level,
            line: line.to_owned(),
            statuses: self
                .statuses
                .iter()
                .map(|path| fs::read_to_string(path).ok())
                .collect(),
        });
    }
}

fn info(line: &str) -> (Level, String) {
    (Level::Info, line.to_owned())
}

fn error(line: &str) -> (Level, String) {
    (Level::Error, line.to_owned())
}

/// Checks `line` is the error logged for the first failure of a write that
/// is then retried.
fn assert_retrying(line: &(Level, String), needle: &str) {
    assert_eq!(line.0, Level::Error, "{}", line.1);
    assert!(
        line.1.contains(needle) && line.1.ends_with(", retrying"),
        "{}",
        line.1
    );
}

/// Checks `line` is the error logged again for a write that is still
/// failing `after` its first failure.
fn assert_still_failing(line: &(Level, String), needle: &str, after: &str) {
    assert_eq!(line.0, Level::Error, "{}", line.1);
    assert!(
        line.1.contains(needle) && line.1.ends_with(&format!(", still failing after {after}")),
        "{}",
        line.1
    );
}

/// Monitors answering with the input set per bus, `None` for unreadable.
#[derive(Clone, Default)]
struct FakeDdc {
    inputs: Rc<RefCell<HashMap<u32, Option<u8>>>>,
    reads: Rc<RefCell<Vec<u32>>>,
}

impl FakeDdc {
    fn set(&self, bus: u32, input: Option<u8>) {
        self.inputs.borrow_mut().insert(bus, input);
    }

    fn take_reads(&self) -> Vec<u32> {
        self.reads.borrow_mut().drain(..).collect()
    }
}

impl Ddc for FakeDdc {
    fn read_input(&mut self, bus: u32) -> Option<u8> {
        self.reads.borrow_mut().push(bus);
        self.inputs.borrow().get(&bus).copied().flatten()
    }
}

/// Starts a daemon for DP-1 and DP-3, both expecting [`EXPECTED`].
fn try_start(tree: &Tree, ddc: FakeDdc, journal: &Journal) -> Option<Daemon<FakeDdc, Journal>> {
    Daemon::start(
        tree.paths.clone(),
        ddc,
        journal.clone(),
        &[(DP1.to_owned(), EXPECTED), (DP3.to_owned(), EXPECTED)],
    )
}

/// Starts a daemon for DP-1 and DP-3, both showing the expected input.
fn start(tree: &Tree) -> (Daemon<FakeDdc, Journal>, FakeDdc, Journal) {
    let ddc = FakeDdc::default();
    ddc.set(DP1_BUS, Some(EXPECTED));
    ddc.set(DP3_BUS, Some(EXPECTED));
    let journal = Journal::new(tree);
    let daemon = try_start(tree, ddc.clone(), &journal).expect("daemon starts");
    journal.take();
    tree.clear_uevent();
    (daemon, ddc, journal)
}

/// Polls with DP-1 on another input until it's forced off.
fn force_off(daemon: &mut Daemon<FakeDdc, Journal>, ddc: &FakeDdc, t: u64) {
    ddc.set(DP1_BUS, Some(OTHER));
    for i in 0..u64::from(MISMATCH_LIMIT) {
        daemon.poll(secs(t + i));
    }
}

/// Polls with DP-1 unreadable until, if it was forced off, it's in
/// failsafe.
fn fail(daemon: &mut Daemon<FakeDdc, Journal>, ddc: &FakeDdc, t: u64) {
    ddc.set(DP1_BUS, None);
    for i in 0..u64::from(FAILURE_LIMIT) {
        daemon.poll(secs(t + i));
    }
}

#[test]
fn startup_restores_connectors_then_unpins() {
    let tree = Tree::new();
    tree.set_status(DP1, "off\n");
    tree.set_status(DP3, "off\n");
    tree.pinned();
    let journal = Journal::new(&tree);
    try_start(&tree, FakeDdc::default(), &journal).expect("daemon starts");

    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: using /dev/i2c-7, expecting input 0x0f"),
            info("card1-DP-3: using /dev/i2c-4, expecting input 0x0f"),
            info("card1: restoring runtime PM to auto"),
        ]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
    assert_eq!(tree.status(DP3).as_deref(), Some("detect\n"));
    assert_eq!(tree.uevent().as_deref(), Some(UEVENT));
    assert_eq!(tree.control().as_deref(), Some("auto\n"));
    assert_eq!(tree.saved(), None);
}

#[test]
fn startup_without_an_i2c_bus_fails() {
    let tree = Tree::new();
    fs::create_dir_all(tree.connector("card1-HDMI-A-1")).unwrap();
    let journal = Journal::new(&tree);
    let daemon = Daemon::start(
        tree.paths.clone(),
        FakeDdc::default(),
        journal.clone(),
        &[(DP1.to_owned(), 15), ("card1-HDMI-A-1".to_owned(), 15)],
    );
    assert!(daemon.is_none());
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: using /dev/i2c-7, expecting input 0x0f"),
            error("card1-HDMI-A-1: no I2C bus found"),
        ]
    );
    // Nothing was forced yet
    assert_eq!(tree.status(DP1).as_deref(), Some("connected\n"));
}

#[test]
fn wrong_input_forces_off_and_pins_then_expected_input_restores() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);

    force_off(&mut daemon, &ddc, 0);
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: input is 0x11, forcing off"),
            info("card1: keeping runtime PM on (was auto)"),
        ]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("off\n"));
    assert_eq!(tree.status(DP3).as_deref(), Some("detect\n"));
    assert_eq!(tree.uevent().as_deref(), Some(UEVENT));
    assert_eq!(tree.control().as_deref(), Some("on\n"));
    assert_eq!(tree.saved().as_deref(), Some("auto\n"));

    ddc.set(DP1_BUS, Some(EXPECTED));
    tree.clear_uevent();
    daemon.poll(secs(3));
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: input is 0x0f, restoring"),
            info("card1: restoring runtime PM to auto"),
        ]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
    assert_eq!(tree.uevent().as_deref(), Some(UEVENT));
    assert_eq!(tree.control().as_deref(), Some("auto\n"));
    assert_eq!(tree.saved(), None);
    assert_eq!(daemon.next_deadline(), None);
}

#[test]
fn unreadable_while_off_enters_failsafe_and_stays_pinned() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    force_off(&mut daemon, &ddc, 0);
    journal.take();

    fail(&mut daemon, &ddc, 3);
    assert_eq!(
        journal.take(),
        [error(
            "card1-DP-1: DDC/CI unreadable while forced off, restoring until DDC/CI is readable again"
        )]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
    assert_eq!(tree.control().as_deref(), Some("on\n"));
    assert_eq!(tree.saved().as_deref(), Some("auto\n"));
}

#[test]
fn missing_edid_is_redetected_without_holding_up_other_connectors() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    force_off(&mut daemon, &ddc, 0);
    fail(&mut daemon, &ddc, 3);
    journal.take();
    ddc.take_reads();

    tree.lose_edid(DP1);
    tree.write(&tree.trigger(DP1), "");
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(10));
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: input is 0x0f, leaving failsafe"),
            info("card1-DP-1: no EDID, re-detecting (1/5)"),
        ]
    );
    assert_eq!(daemon.next_deadline(), Some(secs(11)));

    // DP-3 is still polled meanwhile, and DP-1 isn't
    ddc.set(DP3_BUS, Some(OTHER));
    for t in 0..3 {
        daemon.poll(secs(10) + Duration::from_millis(100 * t));
    }
    assert_eq!(
        ddc.take_reads(),
        [DP1_BUS, DP3_BUS, DP3_BUS, DP3_BUS, DP3_BUS]
    );
    assert_eq!(
        journal.take(),
        [info("card1-DP-3: input is 0x11, forcing off")]
    );
    assert_eq!(tree.status(DP3).as_deref(), Some("off\n"));
    ddc.set(DP3_BUS, Some(EXPECTED));

    daemon.tick(secs(11));
    assert_eq!(tree.read(&tree.trigger(DP1)).as_deref(), Some("1\n"));
    assert_eq!(tree.status(DP1).as_deref(), Some("off\n"));
    assert_eq!(daemon.next_deadline(), Some(secs(13)));

    // The re-detect brought the EDID
    tree.write(&tree.connector(DP1).join("edid"), EDID);
    tree.clear_uevent();
    daemon.tick(secs(13));
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
    assert_eq!(tree.uevent().as_deref(), Some(UEVENT));
    assert_eq!(daemon.next_deadline(), None);
    assert_eq!(journal.take(), []);
    // DP-3 still holds the pin
    assert_eq!(tree.control().as_deref(), Some("on\n"));

    daemon.poll(secs(14));
    assert_eq!(ddc.take_reads(), [DP1_BUS, DP3_BUS]);
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-3: input is 0x0f, restoring"),
            info("card1: restoring runtime PM to auto"),
        ]
    );
}

#[test]
fn missing_trigger_stops_the_redetect() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    force_off(&mut daemon, &ddc, 0);
    fail(&mut daemon, &ddc, 3);
    journal.take();

    tree.lose_edid(DP1);
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(10));
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: input is 0x0f, leaving failsafe"),
            error(&format!(
                "card1-DP-1: no EDID, and {} is missing",
                tree.trigger(DP1).display()
            )),
            info("card1: restoring runtime PM to auto"),
        ]
    );
    assert_eq!(daemon.next_deadline(), None);
}

#[test]
fn restore_forces_detect_before_unpinning() {
    let tree = Tree::new();
    tree.set_status(DP1, "off\n");
    tree.set_status(DP3, "off\n");
    tree.pinned();
    let mut journal = Journal::new(&tree);
    assert!(daemon::restore(&tree.paths, &mut journal, [DP1, DP3]));
    let detect = Some("detect\n".to_owned());
    assert_eq!(
        journal.take_lines(),
        [Line {
            level: Level::Info,
            line: "card1: restoring runtime PM to auto".into(),
            statuses: vec![detect.clone(), detect],
        }]
    );
    assert_eq!(tree.uevent().as_deref(), Some(UEVENT));
    assert_eq!(tree.control().as_deref(), Some("auto\n"));
    assert_eq!(tree.saved(), None);
}

#[test]
fn restore_carries_on_past_failed_writes() {
    let tree = Tree::new();
    tree.pinned();
    tree.break_file(&tree.connector(DP1).join("status"));
    tree.set_status(DP3, "off\n");
    let mut journal = Journal::new(&tree);
    assert!(!daemon::restore(&tree.paths, &mut journal, [DP1, DP3]));
    let lines = journal.take();
    assert_eq!(lines.len(), 2);
    assert_eq!(lines[0].0, Level::Error);
    assert!(
        lines[0].1.starts_with("card1-DP-1: can't force detect: "),
        "{}",
        lines[0].1
    );
    assert_eq!(lines[1], info("card1: restoring runtime PM to auto"));
    assert_eq!(tree.status(DP3).as_deref(), Some("detect\n"));
    assert_eq!(tree.control().as_deref(), Some("auto\n"));
}

#[test]
fn restore_without_pins_only_forces_detect() {
    let tree = Tree::new();
    tree.set_status(DP1, "off\n");
    let mut journal = Journal::new(&tree);
    assert!(daemon::restore(&tree.paths, &mut journal, [DP1]));
    assert_eq!(journal.take(), []);
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
    assert_eq!(tree.control().as_deref(), Some("auto\n"));
}

#[test]
fn restore_without_a_runtime_directory_still_restores_connectors() {
    let tree = Tree::new();
    tree.set_status(DP1, "off\n");
    let paths = Paths {
        runtime: None,
        ..tree.paths.clone()
    };
    let mut journal = Journal::new(&tree);
    assert!(!daemon::restore(&paths, &mut journal, [DP1]));
    assert_eq!(journal.take(), [error("RUNTIME_DIRECTORY is not set")]);
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
}

#[test]
fn failed_force_off_is_retried_every_poll() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    let status = tree.connector(DP1).join("status");
    tree.break_file(&status);
    force_off(&mut daemon, &ddc, 0);
    let lines = journal.take();
    assert_eq!(
        lines[..2],
        [
            info("card1-DP-1: input is 0x11, forcing off"),
            info("card1: keeping runtime PM on (was auto)"),
        ]
    );
    assert_eq!(lines.len(), 3, "{lines:?}");
    assert_retrying(&lines[2], "card1-DP-1: can't force off: ");

    // Quietly, keeping the GPU pinned meanwhile
    for t in 3..6 {
        daemon.poll(secs(t));
    }
    assert_eq!(journal.take(), []);
    assert_eq!(tree.uevent().as_deref(), Some(""));
    assert_eq!(tree.control().as_deref(), Some("on\n"));

    tree.fix_file(&status, "connected\n");
    daemon.poll(secs(6));
    assert_eq!(
        journal.take(),
        [info("card1-DP-1: retry succeeded after 4s")]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("off\n"));
    assert_eq!(tree.uevent().as_deref(), Some(UEVENT));
}

#[test]
fn failed_pin_is_retried_without_forcing_off() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    tree.break_file(&tree.control_path());
    force_off(&mut daemon, &ddc, 0);
    let lines = journal.take();
    assert_eq!(lines[0], info("card1-DP-1: input is 0x11, forcing off"));
    assert_eq!(lines.len(), 2, "{lines:?}");
    assert_retrying(&lines[1], "/class/drm/card1/device/power/control: ");

    // Never forced off without the GPU pinned
    for t in 3..6 {
        daemon.poll(secs(t));
    }
    assert_eq!(journal.take(), []);
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
    assert_eq!(tree.saved(), None);

    tree.fix_file(&tree.control_path(), "auto\n");
    daemon.poll(secs(6));
    assert_eq!(
        journal.take(),
        [
            info("card1: keeping runtime PM on (was auto)"),
            info("card1-DP-1: retry succeeded after 4s"),
        ]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("off\n"));
}

#[test]
fn failed_restore_is_retried_every_poll() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    force_off(&mut daemon, &ddc, 0);
    journal.take();
    let status = tree.connector(DP1).join("status");
    tree.break_file(&status);
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(3));
    let lines = journal.take();
    assert_eq!(lines[0], info("card1-DP-1: input is 0x0f, restoring"));
    assert_eq!(lines.len(), 2, "{lines:?}");
    assert_retrying(&lines[1], "card1-DP-1: can't force detect: ");

    daemon.poll(secs(4));
    assert_eq!(journal.take(), []);
    assert_eq!(tree.control().as_deref(), Some("on\n"));

    tree.fix_file(&status, "off\n");
    daemon.poll(secs(5));
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: retry succeeded after 2s"),
            info("card1: restoring runtime PM to auto"),
        ]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
}

#[test]
fn failed_unpin_is_retried_every_poll() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    force_off(&mut daemon, &ddc, 0);
    journal.take();
    tree.break_file(&tree.control_path());
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(3));
    let lines = journal.take();
    assert_eq!(lines[0], info("card1-DP-1: input is 0x0f, restoring"));
    assert_eq!(lines.len(), 2, "{lines:?}");
    assert_retrying(&lines[1], "/class/drm/card1/device/power/control: ");
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));

    daemon.poll(secs(4));
    assert_eq!(journal.take(), []);
    assert_eq!(tree.saved().as_deref(), Some("auto\n"));

    tree.fix_file(&tree.control_path(), "on\n");
    daemon.poll(secs(5));
    assert_eq!(
        journal.take(),
        [
            info("card1: restoring runtime PM to auto"),
            info("card1: retry succeeded after 2s"),
        ]
    );
    assert_eq!(tree.control().as_deref(), Some("auto\n"));
    assert_eq!(tree.saved(), None);
}

#[test]
fn retrying_stops_once_the_write_isnt_needed() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    let status = tree.connector(DP1).join("status");
    tree.break_file(&status);
    force_off(&mut daemon, &ddc, 0);
    journal.take();

    // Switched back before forcing off worked, so the pin goes too
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(3));
    assert_eq!(
        journal.take(),
        [info("card1: restoring runtime PM to auto")]
    );

    // A later failure is logged afresh, and a success isn't a retry
    force_off(&mut daemon, &ddc, 4);
    let lines = journal.take();
    assert_eq!(lines.len(), 3, "{lines:?}");
    assert_retrying(&lines[2], "card1-DP-1: can't force off: ");
    tree.fix_file(&status, "connected\n");
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(7));
    journal.take();
    force_off(&mut daemon, &ddc, 8);
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: input is 0x11, forcing off"),
            info("card1: keeping runtime PM on (was auto)"),
        ]
    );
}

#[test]
fn failed_replug_is_retried_every_interval() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    force_off(&mut daemon, &ddc, 0);
    fail(&mut daemon, &ddc, 3);
    tree.lose_edid(DP1);
    tree.write(&tree.trigger(DP1), "");
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(10));
    daemon.tick(secs(11));
    journal.take();

    let status = tree.connector(DP1).join("status");
    tree.break_file(&status);
    daemon.tick(secs(13));
    let lines = journal.take();
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_retrying(&lines[0], "card1-DP-1: can't force detect: ");
    // Forced off meanwhile, so retried every interval
    assert_eq!(daemon.next_deadline(), Some(secs(14)));
    daemon.tick(secs(14));
    assert_eq!(journal.take(), []);

    tree.fix_file(&status, "off\n");
    tree.write(&tree.connector(DP1).join("edid"), EDID);
    daemon.tick(secs(15));
    assert_eq!(
        journal.take(),
        [
            info("card1-DP-1: retry succeeded after 2s"),
            info("card1: restoring runtime PM to auto"),
        ]
    );
    assert_eq!(tree.status(DP1).as_deref(), Some("detect\n"));
    assert_eq!(daemon.next_deadline(), None);
}

#[test]
fn startup_fails_when_a_connector_cant_be_restored() {
    let tree = Tree::new();
    tree.break_file(&tree.connector(DP1).join("status"));
    let journal = Journal::new(&tree);
    let daemon = try_start(&tree, FakeDdc::default(), &journal);
    assert!(daemon.is_none());
    let lines = journal.take();
    let (level, line) = lines.last().unwrap();
    assert_eq!(*level, Level::Error);
    assert!(
        line.starts_with("card1-DP-1: can't force detect: "),
        "{line}"
    );
}

#[test]
fn step_polls_an_interval_apart_and_wakes_for_redetects() {
    let tree = Tree::new();
    let (mut daemon, ddc, _journal) = start(&tree);

    // Polls straight away, then an interval after that poll finished
    assert_eq!(daemon.step(clock(&[0, 200]), ms(0)), (ms(1200), ms(1200)));
    assert_eq!(ddc.take_reads(), [DP1_BUS, DP3_BUS]);
    assert_eq!(daemon.step(clock(&[500]), ms(1200)), (ms(1200), ms(1200)));
    assert_eq!(ddc.take_reads(), []);

    force_off(&mut daemon, &ddc, 2);
    fail(&mut daemon, &ddc, 5);
    tree.lose_edid(DP1);
    tree.write(&tree.trigger(DP1), "");
    ddc.set(DP1_BUS, Some(EXPECTED));
    ddc.take_reads();

    // The re-detect this poll schedules wakes it before the next poll
    assert_eq!(
        daemon.step(clock(&[10_000, 10_200]), ms(10_000)),
        (ms(11_200), ms(11_000))
    );
    assert_eq!(ddc.take_reads(), [DP1_BUS, DP3_BUS]);
    // which triggers the hotplug without polling, then sleeps until the
    // poll as the replug is later
    assert_eq!(
        daemon.step(clock(&[11_000]), ms(11_200)),
        (ms(11_200), ms(11_200))
    );
    assert_eq!(tree.read(&tree.trigger(DP1)).as_deref(), Some("1\n"));
    assert_eq!(ddc.take_reads(), []);
    // That poll leaves DP-1 alone until its replug
    assert_eq!(
        daemon.step(clock(&[11_200, 11_300]), ms(11_200)),
        (ms(12_300), ms(12_300))
    );
    assert_eq!(ddc.take_reads(), [DP3_BUS]);
}

#[test]
fn lasting_failure_is_logged_every_minute() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    let status = tree.connector(DP1).join("status");
    tree.break_file(&status);
    force_off(&mut daemon, &ddc, 0);
    journal.take();

    for t in 3..62 {
        daemon.poll(secs(t));
    }
    assert_eq!(journal.take(), []);
    daemon.poll(secs(62));
    let lines = journal.take();
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_still_failing(&lines[0], "card1-DP-1: can't force off: ", "1m");

    for t in 63..122 {
        daemon.poll(secs(t));
    }
    assert_eq!(journal.take(), []);
    daemon.poll(secs(122));
    let lines = journal.take();
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_still_failing(&lines[0], "card1-DP-1: can't force off: ", "2m");

    tree.fix_file(&status, "connected\n");
    daemon.poll(secs(123));
    assert_eq!(
        journal.take(),
        [info("card1-DP-1: retry succeeded after 2m")]
    );
}

#[test]
fn changed_error_is_logged_straight_away() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    let status = tree.connector(DP1).join("status");
    tree.break_file(&status);
    force_off(&mut daemon, &ddc, 0);
    journal.take();

    // Now a write that finds nothing there
    fs::remove_dir(&status).unwrap();
    symlink(tree.root.join("nowhere/status"), &status).unwrap();
    daemon.poll(secs(3));
    let lines = journal.take();
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_still_failing(&lines[0], "No such file or directory", "1s");
    daemon.poll(secs(4));
    assert_eq!(journal.take(), []);
}

#[test]
fn lasting_unpin_failure_is_logged_every_minute() {
    let tree = Tree::new();
    let (mut daemon, ddc, journal) = start(&tree);
    force_off(&mut daemon, &ddc, 0);
    tree.break_file(&tree.control_path());
    ddc.set(DP1_BUS, Some(EXPECTED));
    daemon.poll(secs(3));
    journal.take();

    for t in 4..63 {
        daemon.poll(secs(t));
    }
    assert_eq!(journal.take(), []);
    daemon.poll(secs(63));
    let lines = journal.take();
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_still_failing(&lines[0], "/class/drm/card1/device/power/control: ", "1m");

    tree.fix_file(&tree.control_path(), "on\n");
    daemon.poll(secs(64));
    assert_eq!(
        journal.take(),
        [
            info("card1: restoring runtime PM to auto"),
            info("card1: retry succeeded after 1m"),
        ]
    );
}
