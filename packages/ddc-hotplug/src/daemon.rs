//! Performs what [`crate::plan`] decides against the real system.

use std::io;
use std::path::Path;
use std::thread;
use std::time::{Duration, Instant};

use crate::ddc::Ddc;
use crate::plan::{EdidCheck, INTERVAL, Level, Plan, Status, System};
use crate::{Log, Paths, drm, pm};

/// The real sysfs, debugfs and runtime directory.
struct Sys<L> {
    paths: Paths,
    log: L,
}

impl<L: Log> System for Sys<L> {
    fn log(&mut self, level: Level, line: &str) {
        self.log.log(level, line);
    }

    fn force(&mut self, connector: &str, status: Status) -> io::Result<()> {
        drm::force_status(&self.paths, connector, status)
    }

    fn pin(&mut self, card: &str) -> io::Result<()> {
        pm::pin(&self.paths, card, &mut self.log)
    }

    fn unpin(&mut self, card: &str) -> io::Result<()> {
        pm::unpin(&self.paths, card, &mut self.log)
    }

    fn check_edid(&mut self, connector: &str) -> EdidCheck {
        drm::check_edid(&self.paths, connector)
    }

    fn trigger_hotplug(&mut self, trigger: &Path) -> io::Result<()> {
        drm::trigger_hotplug(trigger)
    }
}

pub struct Daemon<D, L> {
    sys: Sys<L>,
    ddc: D,
    plan: Plan,
}

impl<D: Ddc, L: Log> Daemon<D, L> {
    /// Finds each connector's I2C bus, then undoes a forced off connector or
    /// a pin left behind by a previous run whose ExecStopPost failed. `None`
    /// when a connector has no I2C bus or that can't be undone, which has
    /// been logged.
    pub fn start(paths: Paths, ddc: D, mut log: L, connectors: &[(String, u8)]) -> Option<Self> {
        let mut plan = Vec::with_capacity(connectors.len());
        for (connector, expected) in connectors {
            let Some(bus) = drm::find_bus(&paths, connector) else {
                log.log(Level::Error, &format!("{connector}: no I2C bus found"));
                return None;
            };
            log.log(
                Level::Info,
                &format!("{connector}: using /dev/i2c-{bus}, expecting input 0x{expected:02x}"),
            );
            plan.push((connector.clone(), *expected, bus));
        }

        if !restore(&paths, &mut log, connectors.iter().map(|(c, _)| c.as_str())) {
            return None;
        }

        Some(Self {
            sys: Sys { paths, log },
            ddc,
            plan: Plan::new(plan),
        })
    }

    /// Reads every connector that isn't having its EDID re-detected.
    pub fn poll(&mut self, now: Duration) {
        for i in self.plan.connectors() {
            if !self.plan.polling(i) {
                continue;
            }
            let reading = self.ddc.read_input(self.plan.bus(i));
            self.plan.poll(&mut self.sys, i, reading, now);
        }
    }

    /// Takes the EDID re-detect steps that are due.
    pub fn tick(&mut self, now: Duration) {
        self.plan.due(&mut self.sys, now);
    }

    /// When [`Daemon::tick`] next has something to do.
    pub fn next_deadline(&self) -> Option<Duration> {
        self.plan.next_deadline()
    }

    /// Polls every [`INTERVAL`] and re-detects EDIDs in between.
    pub fn run(mut self) -> ! {
        let start = Instant::now();
        let mut next_poll = Duration::ZERO;
        loop {
            let wake;
            (next_poll, wake) = self.step(|| start.elapsed(), next_poll);
            thread::sleep(wake.saturating_sub(start.elapsed()));
        }
    }

    /// One turn of [`Daemon::run`]: takes the re-detect steps that are due,
    /// then polls if `next_poll` has come. `clock` is read again after
    /// polling, so the next poll is [`INTERVAL`] after this one finished.
    /// Returns when to poll next and when to wake up.
    pub fn step(
        &mut self,
        clock: impl Fn() -> Duration,
        next_poll: Duration,
    ) -> (Duration, Duration) {
        let now = clock();
        self.tick(now);
        let next_poll = if now >= next_poll {
            self.poll(now);
            clock() + INTERVAL
        } else {
            next_poll
        };
        let wake = self
            .next_deadline()
            .map_or(next_poll, |deadline| deadline.min(next_poll));
        (next_poll, wake)
    }
}

/// Puts every connector back to detect and unpins every GPU pinned by
/// [`Daemon`], which has to work even if it crashed. Returns whether
/// everything was restored.
pub fn restore<'a>(
    paths: &Paths,
    log: &mut dyn Log,
    connectors: impl IntoIterator<Item = &'a str>,
) -> bool {
    let mut ok = true;
    for connector in connectors {
        if let Err(error) = drm::force_status(paths, connector, Status::Detect) {
            log.log(Level::Error, &error.to_string());
            ok = false;
        }
    }
    pm::unpin_all(paths, log) && ok
}
