//! Unplugs monitors showing another input.
//!
//! `run` forces a DRM connector off while its monitor reports (over DDC/CI)
//! an input source other than the expected one, so everything sees an
//! unplug. `restore` puts each connector back to detect and restores the
//! runtime PM of every GPU `run` pinned, for ExecStopPost.

pub mod daemon;
pub mod ddc;
pub mod drm;
pub mod plan;
pub mod pm;

use std::fmt::Display;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::plan::Level;

/// The filesystem roots everything is read from and written to.
#[derive(Debug, Clone)]
pub struct Paths {
    /// `/sys`
    pub sys: PathBuf,
    /// `/sys/kernel/debug`
    pub debugfs: PathBuf,
    /// `/proc`
    pub proc: PathBuf,
    /// `$RUNTIME_DIRECTORY`, where pinned GPUs' runtime PM is saved. Only
    /// pinning and unpinning need it, so without it restore still puts
    /// every connector back.
    pub runtime: Option<PathBuf>,
}

impl Paths {
    pub fn from_env() -> Self {
        Self {
            sys: "/sys".into(),
            debugfs: "/sys/kernel/debug".into(),
            proc: "/proc".into(),
            runtime: std::env::var_os("RUNTIME_DIRECTORY")
                .filter(|runtime| !runtime.is_empty())
                .map(PathBuf::from),
        }
    }
}

/// Where log lines go.
pub trait Log {
    fn log(&mut self, level: Level, line: &str);
}

/// Logs [`Level::Info`] to stdout and [`Level::Error`] to stderr, which
/// journald keeps apart by priority.
pub struct Stdio;

impl Log for Stdio {
    fn log(&mut self, level: Level, line: &str) {
        match level {
            Level::Info => println!("{line}"),
            Level::Error => eprintln!("{line}"),
        }
    }
}

/// Prefixes an error with what it happened to, e.g. a path.
fn context(what: impl Display) -> impl FnOnce(io::Error) -> io::Error {
    move |error| io::Error::new(error.kind(), format!("{what}: {error}"))
}

/// Writes like `echo`, with a trailing newline.
fn echo(path: &Path, value: &str) -> io::Result<()> {
    fs::write(path, format!("{value}\n")).map_err(context(path.display()))
}

/// Reads like `$(<path)`, without trailing newlines.
fn read(path: &Path) -> io::Result<String> {
    let mut value = fs::read_to_string(path).map_err(context(path.display()))?;
    value.truncate(value.trim_end_matches('\n').len());
    Ok(value)
}
