//! The decision logic: given what each connector's monitor reports over
//! DDC/CI, decide which connectors to force off or back on, which GPUs to
//! pin and what to log.
//!
//! Everything the plan does to the system goes through [`System`], and
//! readings come in with the time they were made at, so every scenario can
//! be tested against a fake system.

use std::collections::{BTreeMap, BTreeSet};
use std::io;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Time between polls.
pub const INTERVAL: Duration = Duration::from_secs(1);
/// Wrong input reads in a row before forcing off.
pub const MISMATCH_LIMIT: u32 = 3;
/// Failed reads in a row of a forced off connector before restoring it.
pub const FAILURE_LIMIT: u32 = 5;
/// Time after leaving failsafe on another input in which re-entering it
/// sticks.
pub const FLAP_WINDOW: Duration = Duration::from_secs(300);
/// Re-detects of a restored connector that came back without an EDID.
pub const EDID_RETRIES: u32 = 5;
/// Wait between deciding to re-detect and triggering the hotplug.
const TRIGGER_DELAY: Duration = Duration::from_secs(1);
/// Lets the compositor see the unplug before the replug.
const REPLUG_DELAY: Duration = Duration::from_secs(2);
/// How often a write that keeps failing is logged again.
const REMIND_EVERY: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    /// Left to the kernel.
    Detect,
    /// Forced off as its monitor shows another input.
    Off,
    /// Forced off but unreadable over DDC/CI, so restored until DDC/CI is
    /// readable again.
    Failsafe,
}

/// A value for a connector's sysfs `status`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Off,
    Detect,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Detect => "detect",
        }
    }
}

/// Where a log line goes: stdout or stderr.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Level {
    Info,
    Error,
}

/// What the plan does to the system. A failed write leaves the plan where
/// it was, so whatever called for the write retries it on the connector's
/// next turn. A run of failures is logged when it starts, when its error
/// changes, every [`REMIND_EVERY`], and when it ends.
pub trait System {
    fn log(&mut self, level: Level, line: &str);
    /// Writes `status` to the connector and sends its card a hotplug uevent.
    fn force(&mut self, connector: &str, status: Status) -> io::Result<()>;
    /// Pins the card's runtime PM on, saving its old value.
    fn pin(&mut self, card: &str) -> io::Result<()>;
    /// Restores the runtime PM the card had before [`System::pin`].
    fn unpin(&mut self, card: &str) -> io::Result<()>;
    /// Looks at the connector's EDID.
    fn check_edid(&mut self, connector: &str) -> EdidCheck;
    /// Writes to a connector's debugfs `trigger_hotplug`. A failure gives up
    /// the re-detect instead of retrying it.
    fn trigger_hotplug(&mut self, trigger: &Path) -> io::Result<()>;
}

/// What [`System::check_edid`] found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EdidCheck {
    pub has_edid: bool,
    /// Whether the connector's status reads `connected`.
    pub connected: bool,
    /// The connector's debugfs `trigger_hotplug`.
    pub trigger: PathBuf,
    pub trigger_exists: bool,
}

/// The next step of an EDID re-detect.
#[derive(Debug, Clone, PartialEq, Eq)]
enum EdidStep {
    /// Trigger a hotplug through the connector's `trigger_hotplug`.
    Trigger(PathBuf),
    /// Force the connector back to detect.
    Replug,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Edid {
    /// Which re-detect this is, from 1.
    attempt: u32,
    /// When to take the step.
    at: Duration,
    step: EdidStep,
}

#[derive(Debug, Clone)]
struct Connector {
    name: String,
    card: String,
    expected: u8,
    /// The I2C bus its monitor answers DDC/CI on.
    bus: u32,
    state: State,
    mismatches: u32,
    failures: u32,
    left_failsafe: Option<Duration>,
    stuck: bool,
    /// The EDID re-detect in progress, during which the connector isn't
    /// polled.
    edid: Option<Edid>,
    /// Whether a write failed this turn, to be retried on the next.
    failed: bool,
    /// The run of failures the connector's writes are in, if a write failed
    /// on its last turn or this one.
    failing: Option<Failing>,
}

/// A run of failures of the same write.
#[derive(Debug, Clone)]
struct Failing {
    since: Duration,
    /// When it was last logged.
    logged: Duration,
    /// The error it was last logged with.
    error: String,
}

/// The card of a connector, e.g. `card1` for `card1-DP-1`.
pub fn card(connector: &str) -> &str {
    connector
        .split_once('-')
        .map_or(connector, |(card, _)| card)
}

/// Connectors are referred to by their index in what [`Plan::new`] was
/// given.
#[derive(Debug, Clone)]
pub struct Plan {
    connectors: Vec<Connector>,
    /// Cards whose runtime PM is pinned on.
    pinned: BTreeSet<String>,
    /// Cards whose unpinning is failing.
    unpin_failing: BTreeMap<String, Failing>,
}

impl Plan {
    /// Starts with every connector (with its expected input and I2C bus) in
    /// detect and no card pinned, which is what startup puts the system in.
    pub fn new(connectors: impl IntoIterator<Item = (String, u8, u32)>) -> Self {
        Self {
            connectors: connectors
                .into_iter()
                .map(|(name, expected, bus)| Connector {
                    card: card(&name).to_owned(),
                    name,
                    expected,
                    bus,
                    state: State::Detect,
                    mismatches: 0,
                    failures: 0,
                    left_failsafe: None,
                    stuck: false,
                    edid: None,
                    failed: false,
                    failing: None,
                })
                .collect(),
            pinned: BTreeSet::new(),
            unpin_failing: BTreeMap::new(),
        }
    }

    /// Every connector's index.
    pub fn connectors(&self) -> Range<usize> {
        0..self.connectors.len()
    }

    pub fn bus(&self, i: usize) -> u32 {
        self.connectors[i].bus
    }

    pub fn state(&self, i: usize) -> State {
        self.connectors[i].state
    }

    /// Whether the connector should be read, which it shouldn't while its
    /// EDID is being re-detected.
    pub fn polling(&self, i: usize) -> bool {
        self.connectors[i].edid.is_none()
    }

    /// When [`Plan::due`] next has something to do.
    pub fn next_deadline(&self) -> Option<Duration> {
        self.connectors
            .iter()
            .filter_map(|c| Some(c.edid.as_ref()?.at))
            .min()
    }

    /// Handles a read of the connector's input source (VCP 0x60), `None`
    /// when DDC/CI couldn't be read.
    pub fn poll(&mut self, sys: &mut impl System, i: usize, reading: Option<u8>, now: Duration) {
        if self.connectors[i].edid.is_some() {
            return;
        }
        self.begin(i);
        match reading {
            Some(input) => self.readable(sys, i, input, now),
            None => self.unreadable(sys, i, now),
        }
        self.settle(sys, i, now);
    }

    fn readable(&mut self, sys: &mut impl System, i: usize, input: u8, now: Duration) {
        let c = &mut self.connectors[i];
        c.failures = 0;
        // A readable monitor showing another input leaves failsafe, unless
        // it's stuck there (see unreadable), with this read as its first
        // mismatch
        if c.state == State::Failsafe && !c.stuck && input != c.expected {
            sys.log(
                Level::Info,
                &format!(
                    "{}: DDC/CI readable again (input 0x{input:02x}), leaving failsafe",
                    c.name
                ),
            );
            c.left_failsafe = Some(now);
            c.mismatches = 0;
            self.set_state(sys, i, State::Detect, now);
        }

        let c = &mut self.connectors[i];
        if input == c.expected {
            c.mismatches = 0;
            c.stuck = false;
            match c.state {
                State::Detect => {}
                State::Off => {
                    if c.failing.is_none() {
                        sys.log(
                            Level::Info,
                            &format!("{}: input is 0x{input:02x}, restoring", c.name),
                        );
                    }
                    if self.force(sys, i, State::Detect, now) {
                        self.ensure_edid(sys, i, now);
                    }
                }
                State::Failsafe => {
                    sys.log(
                        Level::Info,
                        &format!("{}: input is 0x{input:02x}, leaving failsafe", c.name),
                    );
                    self.ensure_edid(sys, i, now);
                }
            }
        } else {
            c.mismatches = c.mismatches.saturating_add(1);
            if c.state == State::Detect && c.mismatches >= MISMATCH_LIMIT {
                if c.failing.is_none() {
                    sys.log(
                        Level::Info,
                        &format!("{}: input is 0x{input:02x}, forcing off", c.name),
                    );
                }
                self.force(sys, i, State::Off, now);
            }
        }
    }

    // Fail-safe: a forced off connector might stop answering DDC/CI
    // (runtime PM is pinned on so the DP AUX channel stays powered, but
    // something else might still take it down, e.g. the monitor losing
    // power), in which case we'd never see the monitor switch back and it
    // would stay dead. Restore it until DDC/CI is readable again, keeping
    // the GPU pinned meanwhile, as only DDC/CI (not HPD) can tell us when
    // that is. Then the expected input leaves failsafe, and another input
    // leaves it too, to be forced off again after MISMATCH_LIMIT reads. So
    // it can't flap on and off, a connector that re-enters failsafe within
    // FLAP_WINDOW of leaving it on another input sticks in failsafe until
    // the expected input has been seen.
    fn unreadable(&mut self, sys: &mut impl System, i: usize, now: Duration) {
        let c = &mut self.connectors[i];
        if c.state != State::Off {
            return;
        }
        c.failures = c.failures.saturating_add(1);
        if c.failures < FAILURE_LIMIT {
            return;
        }
        if c.left_failsafe
            .is_some_and(|left| now.saturating_sub(left) < FLAP_WINDOW)
        {
            c.stuck = true;
            if c.failing.is_none() {
                sys.log(
                    Level::Error,
                    &format!(
                        "{}: DDC/CI unreadable while forced off again within {}s, restoring until input 0x{:02x} is seen",
                        c.name,
                        FLAP_WINDOW.as_secs(),
                        c.expected
                    ),
                );
            }
        } else if c.failing.is_none() {
            sys.log(
                Level::Error,
                &format!(
                    "{}: DDC/CI unreadable while forced off, restoring until DDC/CI is readable again",
                    c.name
                ),
            );
        }
        self.force(sys, i, State::Failsafe, now);
    }

    /// Takes the EDID re-detect steps that are due by `now`.
    pub fn due(&mut self, sys: &mut impl System, now: Duration) {
        for i in 0..self.connectors.len() {
            let Some(Edid { attempt, step, .. }) =
                self.connectors[i].edid.take_if(|edid| edid.at <= now)
            else {
                continue;
            };
            self.begin(i);
            match step {
                EdidStep::Trigger(trigger) => self.trigger(sys, i, attempt, &trigger, now),
                EdidStep::Replug => self.replug(sys, i, attempt, now),
            }
            self.settle(sys, i, now);
        }
    }

    // A monitor switched back to us raises HPD, and amdgpu reads its EDID
    // right then, but the monitor can answer DDC/CI before it serves its
    // EDID, leaving the connector with only the 640x480 fallback mode.
    // Restoring the connector reuses that cached sink, so trigger a real
    // detect through amdgpu's debugfs, then force the connector off and
    // back on, as sway only rereads the modes of an output it sees being
    // plugged in.
    //
    // This starts the re-detect, which goes on from due without holding up
    // the other connectors.
    fn ensure_edid(&mut self, sys: &mut impl System, i: usize, now: Duration) {
        self.check_edid(sys, i, 1, now);
    }

    /// Checks the connector's EDID, scheduling its `attempt`th re-detect if
    /// it still has none.
    fn check_edid(&mut self, sys: &mut impl System, i: usize, attempt: u32, now: Duration) {
        let check = sys.check_edid(&self.connectors[i].name);
        let name = &self.connectors[i].name;
        // Retrying can't help a monitor that's gone
        if check.has_edid || !check.connected {
            return self.finish_edid(sys, i, now);
        }
        if attempt > EDID_RETRIES {
            sys.log(
                Level::Error,
                &format!("{name}: still no EDID after {EDID_RETRIES} re-detects"),
            );
            return self.finish_edid(sys, i, now);
        }
        if !check.trigger_exists {
            sys.log(
                Level::Error,
                &format!(
                    "{name}: no EDID, and {} is missing",
                    check.trigger.display()
                ),
            );
            return self.finish_edid(sys, i, now);
        }
        sys.log(
            Level::Info,
            &format!("{name}: no EDID, re-detecting ({attempt}/{EDID_RETRIES})"),
        );
        self.connectors[i].edid = Some(Edid {
            attempt,
            at: now + TRIGGER_DELAY,
            step: EdidStep::Trigger(check.trigger),
        });
    }

    /// Triggers a real detect, then forces the connector off until the
    /// replug.
    fn trigger(
        &mut self,
        sys: &mut impl System,
        i: usize,
        attempt: u32,
        trigger: &Path,
        now: Duration,
    ) {
        if let Err(error) = sys.trigger_hotplug(trigger) {
            sys.log(
                Level::Error,
                &format!(
                    "{}: no EDID, and can't trigger a hotplug: {error}",
                    self.connectors[i].name
                ),
            );
            return self.finish_edid(sys, i, now);
        }
        if self.force(sys, i, State::Off, now) {
            self.connectors[i].edid = Some(Edid {
                attempt,
                at: now + REPLUG_DELAY,
                step: EdidStep::Replug,
            });
        } else {
            // Never forced off, so there's no replug to wait for
            self.finish_edid(sys, i, now);
        }
    }

    /// Forces the connector back to detect after [`Plan::trigger`], then
    /// checks whether that brought its EDID.
    fn replug(&mut self, sys: &mut impl System, i: usize, attempt: u32, now: Duration) {
        if self.force(sys, i, State::Detect, now) {
            self.check_edid(sys, i, attempt + 1, now);
        } else {
            // It stays forced off until this works, so keep at it
            self.connectors[i].edid = Some(Edid {
                attempt,
                at: now + INTERVAL,
                step: EdidStep::Replug,
            });
        }
    }

    fn finish_edid(&mut self, sys: &mut impl System, i: usize, now: Duration) {
        self.connectors[i].edid = None;
        self.set_state(sys, i, State::Detect, now);
    }

    /// Starts a turn for the connector. Unless its last turn's write failed,
    /// any run of failures is over.
    fn begin(&mut self, i: usize) {
        let c = &mut self.connectors[i];
        if !std::mem::take(&mut c.failed) {
            c.failing = None;
        }
    }

    /// Forces the connector off for [`State::Off`], or back to detect
    /// otherwise, then sets its state to `new`. Returns whether it could:
    /// if not, the state stays as it was, so whatever called for this calls
    /// for it again on the next turn.
    fn force(&mut self, sys: &mut impl System, i: usize, new: State, now: Duration) -> bool {
        // Pin before forcing off, so the GPU can't suspend in between
        if new != State::Detect {
            let card = &self.connectors[i].card;
            if !self.pinned.contains(card) {
                if let Err(error) = sys.pin(card) {
                    self.fail(sys, i, &error, now);
                    return false;
                }
                self.pinned.insert(card.clone());
            }
        }
        let status = match new {
            State::Off => Status::Off,
            State::Detect | State::Failsafe => Status::Detect,
        };
        if let Err(error) = sys.force(&self.connectors[i].name, status) {
            self.fail(sys, i, &error, now);
            return false;
        }
        let c = &mut self.connectors[i];
        log_success(sys, &c.name, c.failing.take(), now);
        self.set_state(sys, i, new, now);
        true
    }

    fn fail(&mut self, sys: &mut impl System, i: usize, error: &io::Error, now: Duration) {
        let c = &mut self.connectors[i];
        c.failed = true;
        c.failing = Some(log_failure(sys, c.failing.take(), error, now));
    }

    fn set_state(&mut self, sys: &mut impl System, i: usize, new: State, now: Duration) {
        self.connectors[i].state = new;
        self.settle(sys, i, now);
    }

    // amdgpu runtime suspends the GPU (BACO) once no connector is connected
    // and no CRTC is active (amdgpu_runtime_idle_check_display() in
    // amdgpu_drv.c), and DP AUX I2C transfers don't wake it, so with every
    // monitor forced off DDC/CI reads fail. Neither does a monitor raising
    // HPD, so a monitor switched back to us stays unplugged until something
    // else wakes the GPU. Keep the GPU's runtime PM pinned on (see force)
    // while any of its connectors is forced off, in failsafe, as failsafe
    // waits for DDC/CI to be readable again, or retrying a write.
    /// Unpins the connector's card once none of its connectors needs it,
    /// which is retried every turn if it fails.
    fn settle(&mut self, sys: &mut impl System, i: usize, now: Duration) {
        let card = &self.connectors[i].card;
        if !self.pinned.contains(card) {
            return;
        }
        if self
            .connectors
            .iter()
            .any(|c| c.card == *card && (c.state != State::Detect || c.failed))
        {
            // Needed again, so a failing unpin isn't being retried any more
            self.unpin_failing.remove(card);
            return;
        }
        match sys.unpin(card) {
            Ok(()) => {
                self.pinned.remove(card);
                log_success(sys, card, self.unpin_failing.remove(card), now);
            }
            Err(error) => {
                let failing = log_failure(sys, self.unpin_failing.remove(card), &error, now);
                self.unpin_failing.insert(card.clone(), failing);
            }
        }
    }
}

/// Adds a failed write to the run of `failing` it's in, logging it if it
/// starts the run, its error changed, or the run was last logged
/// [`REMIND_EVERY`] ago.
fn log_failure(
    sys: &mut impl System,
    failing: Option<Failing>,
    error: &io::Error,
    now: Duration,
) -> Failing {
    let error = error.to_string();
    let Some(mut failing) = failing else {
        sys.log(Level::Error, &format!("{error}, retrying"));
        return Failing {
            since: now,
            logged: now,
            error,
        };
    };
    if error != failing.error || now.saturating_sub(failing.logged) >= REMIND_EVERY {
        sys.log(
            Level::Error,
            &format!(
                "{error}, still failing after {}",
                human(now.saturating_sub(failing.since))
            ),
        );
        failing.logged = now;
        failing.error = error;
    }
    failing
}

/// Logs that a write for `what` worked, if it ends a run of `failing`.
fn log_success(sys: &mut impl System, what: &str, failing: Option<Failing>, now: Duration) {
    if let Some(failing) = failing {
        sys.log(
            Level::Info,
            &format!(
                "{what}: retry succeeded after {}",
                human(now.saturating_sub(failing.since))
            ),
        );
    }
}

/// Formats a duration like `45s`, `5m` or `2h5m`.
fn human(duration: Duration) -> String {
    let secs = duration.as_secs();
    match (secs / 3600, secs / 60 % 60) {
        (0, 0) => format!("{secs}s"),
        (0, minutes) => format!("{minutes}m"),
        (hours, minutes) => format!("{hours}h{minutes}m"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The connectors [`Test::new`] sets up, in order.
    const NAMES: [&str; 3] = ["card1-DP-1", "card1-DP-3", "card0-HDMI-A-1"];
    const DP1: usize = 0;
    const DP3: usize = 1;
    const HDMI: usize = 2;
    const EXPECTED: u8 = 0x0f;
    const OTHER: u8 = 0x11;

    /// What the plan did to the [`Recorder`].
    #[derive(Debug, Clone, PartialEq, Eq)]
    enum Event {
        Log(Level, String),
        Force(String, Status),
        Pin(String),
        Unpin(String),
        CheckEdid(String),
        TriggerHotplug(PathBuf),
    }

    /// Records what the plan does, answering EDID checks with `edid` and
    /// trigger writes with `trigger_written`.
    struct Recorder {
        events: Vec<Event>,
        edid: EdidCheck,
        trigger_written: bool,
    }

    impl System for Recorder {
        fn log(&mut self, level: Level, line: &str) {
            self.events.push(Event::Log(level, line.to_owned()));
        }

        fn force(&mut self, connector: &str, status: Status) -> io::Result<()> {
            self.events.push(Event::Force(connector.to_owned(), status));
            Ok(())
        }

        fn pin(&mut self, card: &str) -> io::Result<()> {
            self.events.push(Event::Pin(card.to_owned()));
            Ok(())
        }

        fn unpin(&mut self, card: &str) -> io::Result<()> {
            self.events.push(Event::Unpin(card.to_owned()));
            Ok(())
        }

        fn check_edid(&mut self, connector: &str) -> EdidCheck {
            self.events.push(Event::CheckEdid(connector.to_owned()));
            self.edid.clone()
        }

        fn trigger_hotplug(&mut self, trigger: &Path) -> io::Result<()> {
            self.events.push(Event::TriggerHotplug(trigger.to_owned()));
            if self.trigger_written {
                Ok(())
            } else {
                Err(io::ErrorKind::PermissionDenied.into())
            }
        }
    }

    /// A plan with a [`Recorder`], returning what each call did.
    struct Test {
        plan: Plan,
        sys: Recorder,
    }

    impl Test {
        /// The first of [`NAMES`] expecting each input. Every connector's
        /// EDID is there, and the trigger can be written.
        fn new(expected: &[u8]) -> Self {
            Self {
                plan: Plan::new(
                    NAMES
                        .iter()
                        .zip(expected)
                        .zip(0..)
                        .map(|((name, &expected), bus)| (name.to_string(), expected, bus)),
                ),
                sys: Recorder {
                    events: Vec::new(),
                    edid: with_edid(),
                    trigger_written: true,
                },
            }
        }

        fn poll(&mut self, connector: usize, reading: Option<u8>, now: Duration) -> Vec<Event> {
            self.plan.poll(&mut self.sys, connector, reading, now);
            std::mem::take(&mut self.sys.events)
        }

        fn due(&mut self, now: Duration) -> Vec<Event> {
            self.plan.due(&mut self.sys, now);
            std::mem::take(&mut self.sys.events)
        }
    }

    fn secs(s: u64) -> Duration {
        Duration::from_secs(s)
    }

    fn plan() -> Test {
        Test::new(&[EXPECTED])
    }

    fn info(line: &str) -> Event {
        Event::Log(Level::Info, line.to_owned())
    }

    fn error(line: &str) -> Event {
        Event::Log(Level::Error, line.to_owned())
    }

    fn force(connector: usize, status: Status) -> Event {
        Event::Force(NAMES[connector].to_owned(), status)
    }

    fn pin() -> Event {
        Event::Pin("card1".to_owned())
    }

    fn unpin() -> Event {
        Event::Unpin("card1".to_owned())
    }

    fn check_edid(connector: usize) -> Event {
        Event::CheckEdid(NAMES[connector].to_owned())
    }

    fn trigger_path() -> PathBuf {
        PathBuf::from("/sys/kernel/debug/dri/0000:03:00.0/DP-1/trigger_hotplug")
    }

    fn trigger() -> Event {
        Event::TriggerHotplug(trigger_path())
    }

    fn check(has_edid: bool, connected: bool, trigger_exists: bool) -> EdidCheck {
        EdidCheck {
            has_edid,
            connected,
            trigger: trigger_path(),
            trigger_exists,
        }
    }

    fn with_edid() -> EdidCheck {
        check(true, true, true)
    }

    fn without_edid() -> EdidCheck {
        check(false, true, true)
    }

    /// Reads another input until `connector` is forced off.
    fn force_off(t: &mut Test, connector: usize, now: Duration) -> Vec<Event> {
        for _ in 1..MISMATCH_LIMIT {
            assert_eq!(t.poll(connector, Some(OTHER), now), []);
        }
        t.poll(connector, Some(OTHER), now)
    }

    /// Fails reads of a forced off `connector` until it enters failsafe.
    fn fail(t: &mut Test, connector: usize, now: Duration) -> Vec<Event> {
        for _ in 1..FAILURE_LIMIT {
            assert_eq!(t.poll(connector, None, now), []);
        }
        t.poll(connector, None, now)
    }

    #[test]
    fn wrong_input_three_times_forces_off_and_pins() {
        let mut t = plan();
        assert_eq!(
            force_off(&mut t, DP1, secs(0)),
            [
                info("card1-DP-1: input is 0x11, forcing off"),
                pin(),
                force(DP1, Status::Off),
            ]
        );
        assert_eq!(t.plan.state(DP1), State::Off);
        // Further wrong reads leave it off
        assert_eq!(t.poll(DP1, Some(OTHER), secs(1)), []);
    }

    #[test]
    fn wrong_input_count_resets_on_expected_input() {
        let mut t = plan();
        assert_eq!(t.poll(DP1, Some(OTHER), secs(0)), []);
        assert_eq!(t.poll(DP1, Some(OTHER), secs(1)), []);
        assert_eq!(t.poll(DP1, Some(EXPECTED), secs(2)), []);
        assert_eq!(t.poll(DP1, Some(OTHER), secs(3)), []);
        assert_eq!(t.poll(DP1, Some(OTHER), secs(4)), []);
        assert_eq!(t.plan.state(DP1), State::Detect);
    }

    #[test]
    fn expected_input_restores_ensures_edid_and_unpins() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(1)),
            [
                info("card1-DP-1: input is 0x0f, restoring"),
                force(DP1, Status::Detect),
                unpin(),
                check_edid(DP1),
            ]
        );
        assert!(t.plan.polling(DP1));
        assert_eq!(t.plan.state(DP1), State::Detect);
        assert_eq!(t.poll(DP1, Some(EXPECTED), secs(2)), []);
    }

    #[test]
    fn off_and_unreadable_five_times_enters_failsafe_still_pinned() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        assert_eq!(
            fail(&mut t, DP1, secs(1)),
            [
                error(
                    "card1-DP-1: DDC/CI unreadable while forced off, restoring until DDC/CI is readable again"
                ),
                force(DP1, Status::Detect),
            ]
        );
        assert_eq!(t.plan.state(DP1), State::Failsafe);
        // Failsafe waits for DDC/CI however long it takes
        for _ in 0..10 {
            assert_eq!(t.poll(DP1, None, secs(2)), []);
        }
        assert_eq!(t.plan.state(DP1), State::Failsafe);
    }

    #[test]
    fn readable_failures_reset_the_failure_count() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        for _ in 1..FAILURE_LIMIT {
            assert_eq!(t.poll(DP1, None, secs(1)), []);
        }
        assert_eq!(t.poll(DP1, Some(OTHER), secs(1)), []);
        for _ in 1..FAILURE_LIMIT {
            assert_eq!(t.poll(DP1, None, secs(1)), []);
        }
        assert_eq!(t.plan.state(DP1), State::Off);
    }

    #[test]
    fn failsafe_left_on_wrong_input_then_forced_off_after_three() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        fail(&mut t, DP1, secs(1));
        assert_eq!(
            t.poll(DP1, Some(OTHER), secs(10)),
            [
                info("card1-DP-1: DDC/CI readable again (input 0x11), leaving failsafe"),
                unpin(),
            ]
        );
        assert_eq!(t.plan.state(DP1), State::Detect);
        // That read was the first mismatch
        assert_eq!(t.poll(DP1, Some(OTHER), secs(11)), []);
        assert_eq!(
            t.poll(DP1, Some(OTHER), secs(12)),
            [
                info("card1-DP-1: input is 0x11, forcing off"),
                pin(),
                force(DP1, Status::Off),
            ]
        );
    }

    #[test]
    fn failsafe_left_on_expected_input_ensures_edid_and_unpins() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        fail(&mut t, DP1, secs(1));
        // Still pinned while the EDID is checked
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(10)),
            [
                info("card1-DP-1: input is 0x0f, leaving failsafe"),
                check_edid(DP1),
                unpin(),
            ]
        );
        assert_eq!(t.plan.state(DP1), State::Detect);
    }

    #[test]
    fn flap_guard_sticks_in_failsafe_until_expected_input() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        fail(&mut t, DP1, secs(1));
        t.poll(DP1, Some(OTHER), secs(100));
        // The read that left failsafe was the first mismatch
        assert_eq!(t.poll(DP1, Some(OTHER), secs(101)), []);
        assert_eq!(t.poll(DP1, Some(OTHER), secs(102)).len(), 3);
        assert_eq!(
            fail(&mut t, DP1, secs(399)),
            [
                error(
                    "card1-DP-1: DDC/CI unreadable while forced off again within 300s, restoring until input 0x0f is seen"
                ),
                force(DP1, Status::Detect),
            ]
        );
        assert_eq!(t.plan.state(DP1), State::Failsafe);
        // Stuck: neither another input nor failures change anything, so
        // there's only the one log line
        for s in 400..410 {
            assert_eq!(t.poll(DP1, Some(OTHER), secs(s)), []);
            assert_eq!(t.poll(DP1, None, secs(s)), []);
        }
        assert_eq!(t.plan.state(DP1), State::Failsafe);
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(1000)),
            [
                info("card1-DP-1: input is 0x0f, leaving failsafe"),
                check_edid(DP1),
                unpin(),
            ]
        );

        // Unstuck, so another input leaves failsafe again
        force_off(&mut t, DP1, secs(1001));
        fail(&mut t, DP1, secs(1002));
        assert_eq!(
            t.poll(DP1, Some(OTHER), secs(1003)),
            [
                info("card1-DP-1: DDC/CI readable again (input 0x11), leaving failsafe"),
                unpin(),
            ]
        );
    }

    #[test]
    fn flap_guard_ends_after_the_window() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        fail(&mut t, DP1, secs(1));
        t.poll(DP1, Some(OTHER), secs(100));
        assert_eq!(t.poll(DP1, Some(OTHER), secs(101)), []);
        assert_eq!(t.poll(DP1, Some(OTHER), secs(102)).len(), 3);
        assert_eq!(
            fail(&mut t, DP1, secs(400)),
            [
                error(
                    "card1-DP-1: DDC/CI unreadable while forced off, restoring until DDC/CI is readable again"
                ),
                force(DP1, Status::Detect),
            ]
        );
    }

    #[test]
    fn card_pinned_once_and_unpinned_when_every_connector_detects() {
        let mut t = Test::new(&[EXPECTED, EXPECTED, 0x11]);
        assert_eq!(
            force_off(&mut t, DP1, secs(0)),
            [
                info("card1-DP-1: input is 0x11, forcing off"),
                pin(),
                force(DP1, Status::Off),
            ]
        );
        assert_eq!(
            force_off(&mut t, DP3, secs(0)),
            [
                info("card1-DP-3: input is 0x11, forcing off"),
                force(DP3, Status::Off),
            ]
        );
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(1)),
            [
                info("card1-DP-1: input is 0x0f, restoring"),
                force(DP1, Status::Detect),
                check_edid(DP1),
            ]
        );
        // Another card is pinned separately
        assert_eq!(t.poll(HDMI, Some(0x0f), secs(1)), []);
        t.poll(HDMI, Some(0x0f), secs(1));
        assert_eq!(
            t.poll(HDMI, Some(0x0f), secs(1)),
            [
                info("card0-HDMI-A-1: input is 0x0f, forcing off"),
                Event::Pin("card0".to_owned()),
                force(HDMI, Status::Off),
            ]
        );
        assert_eq!(
            t.poll(DP3, Some(EXPECTED), secs(2)),
            [
                info("card1-DP-3: input is 0x0f, restoring"),
                force(DP3, Status::Detect),
                unpin(),
                check_edid(DP3),
            ]
        );
    }

    #[test]
    fn failsafe_keeps_the_card_pinned_for_other_connectors() {
        let mut t = Test::new(&[EXPECTED, EXPECTED]);
        force_off(&mut t, DP1, secs(0));
        fail(&mut t, DP1, secs(1));
        force_off(&mut t, DP3, secs(2));
        assert_eq!(
            t.poll(DP3, Some(EXPECTED), secs(3)),
            [
                info("card1-DP-3: input is 0x0f, restoring"),
                force(DP3, Status::Detect),
                check_edid(DP3),
            ]
        );
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(4)),
            [
                info("card1-DP-1: input is 0x0f, leaving failsafe"),
                check_edid(DP1),
                unpin(),
            ]
        );
    }

    /// Restores DP-1 from off without an EDID, scheduling its first
    /// re-detect.
    fn restored() -> Test {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        t.sys.edid = without_edid();
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(10)),
            [
                info("card1-DP-1: input is 0x0f, restoring"),
                force(DP1, Status::Detect),
                unpin(),
                check_edid(DP1),
                info("card1-DP-1: no EDID, re-detecting (1/5)"),
            ]
        );
        t
    }

    /// Runs the re-detect scheduled from an EDID check at `at`, returning
    /// what the EDID check at `at + 3` ending it did.
    fn redetect(t: &mut Test, at: u64) -> Vec<Event> {
        assert_eq!(t.plan.next_deadline(), Some(secs(at + 1)));
        assert_eq!(t.due(secs(at)), []);
        assert_eq!(
            t.due(secs(at + 1)),
            [trigger(), pin(), force(DP1, Status::Off)]
        );
        assert_eq!(t.plan.state(DP1), State::Off);
        assert_eq!(t.plan.next_deadline(), Some(secs(at + 3)));
        assert_eq!(t.due(secs(at + 2)), []);
        // Not polled meanwhile, so the expected input can't restore it
        assert!(!t.plan.polling(DP1));
        assert_eq!(t.poll(DP1, Some(EXPECTED), secs(at + 2)), []);
        let events = t.due(secs(at + 3));
        assert_eq!(
            events[..3],
            [force(DP1, Status::Detect), unpin(), check_edid(DP1)]
        );
        events[3..].to_vec()
    }

    #[test]
    fn edid_redetect_gives_up_after_five_tries() {
        let mut t = restored();
        for attempt in 1..EDID_RETRIES {
            assert_eq!(
                redetect(&mut t, 10 + u64::from(attempt - 1) * 3),
                [info(&format!(
                    "card1-DP-1: no EDID, re-detecting ({}/5)",
                    attempt + 1
                ))]
            );
        }
        assert_eq!(
            redetect(&mut t, 22),
            [error("card1-DP-1: still no EDID after 5 re-detects")]
        );
        assert!(t.plan.polling(DP1));
        assert_eq!(t.plan.state(DP1), State::Detect);
        assert_eq!(t.plan.next_deadline(), None);
    }

    #[test]
    fn edid_redetect_stops_once_the_edid_appears() {
        let mut t = restored();
        t.sys.edid = with_edid();
        assert_eq!(redetect(&mut t, 10), []);
        assert!(t.plan.polling(DP1));
        assert_eq!(t.plan.next_deadline(), None);
    }

    #[test]
    fn edid_redetect_stops_once_disconnected() {
        let mut t = restored();
        t.sys.edid = check(false, false, true);
        assert_eq!(redetect(&mut t, 10), []);
        assert!(t.plan.polling(DP1));
    }

    #[test]
    fn edid_redetect_needs_the_trigger() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        t.sys.edid = check(false, true, false);
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(10)),
            [
                info("card1-DP-1: input is 0x0f, restoring"),
                force(DP1, Status::Detect),
                unpin(),
                check_edid(DP1),
                error(
                    "card1-DP-1: no EDID, and /sys/kernel/debug/dri/0000:03:00.0/DP-1/trigger_hotplug is missing"
                ),
            ]
        );
        assert!(t.plan.polling(DP1));

        let mut t = restored();
        t.sys.trigger_written = false;
        assert_eq!(
            t.due(secs(11)),
            [
                trigger(),
                error("card1-DP-1: no EDID, and can't trigger a hotplug: permission denied"),
            ]
        );
        assert!(t.plan.polling(DP1));
        assert_eq!(t.plan.state(DP1), State::Detect);
    }

    #[test]
    fn edid_redetect_from_failsafe_unpins_at_the_end() {
        let mut t = plan();
        force_off(&mut t, DP1, secs(0));
        fail(&mut t, DP1, secs(1));
        t.sys.edid = without_edid();
        assert_eq!(
            t.poll(DP1, Some(EXPECTED), secs(10)),
            [
                info("card1-DP-1: input is 0x0f, leaving failsafe"),
                check_edid(DP1),
                info("card1-DP-1: no EDID, re-detecting (1/5)"),
            ]
        );
        // Still pinned from failsafe
        assert_eq!(t.due(secs(11)), [trigger(), force(DP1, Status::Off)]);
        t.sys.edid = with_edid();
        assert_eq!(
            t.due(secs(13)),
            [force(DP1, Status::Detect), unpin(), check_edid(DP1)]
        );
    }

    #[test]
    fn edid_redetect_doesnt_hold_up_other_connectors() {
        let mut t = Test::new(&[EXPECTED, EXPECTED]);
        force_off(&mut t, DP1, secs(0));
        t.sys.edid = without_edid();
        t.poll(DP1, Some(EXPECTED), secs(10));
        assert!(t.plan.polling(DP3));
        assert_eq!(
            force_off(&mut t, DP3, secs(10)),
            [
                info("card1-DP-3: input is 0x11, forcing off"),
                pin(),
                force(DP3, Status::Off),
            ]
        );
        // DP-3 keeps the card pinned through DP-1's replug
        assert_eq!(t.due(secs(11)), [trigger(), force(DP1, Status::Off)]);
        t.sys.edid = with_edid();
        assert_eq!(
            t.due(secs(13)),
            [force(DP1, Status::Detect), check_edid(DP1)]
        );
    }

    #[test]
    fn failures_while_detecting_change_nothing() {
        let mut t = plan();
        for s in 0..20 {
            assert_eq!(t.poll(DP1, None, secs(s)), []);
        }
        assert_eq!(t.plan.state(DP1), State::Detect);
        // Nor do they count towards the mismatches
        assert_eq!(t.poll(DP1, Some(OTHER), secs(20)), []);
        assert_eq!(t.poll(DP1, None, secs(21)), []);
        assert_eq!(t.poll(DP1, Some(OTHER), secs(22)), []);
        assert_eq!(t.poll(DP1, Some(OTHER), secs(23)).len(), 3);
    }

    #[test]
    fn card_is_the_connector_prefix() {
        assert_eq!(card("card1-DP-1"), "card1");
        assert_eq!(card("card0-HDMI-A-1"), "card0");
        assert_eq!(card("card1"), "card1");
    }
}
