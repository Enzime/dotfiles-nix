//! Pinning a GPU's runtime PM on.
//!
//! The value a card had before is saved in the runtime directory, which is
//! preserved across restarts, so restore (ExecStopPost) and the next start
//! can put it back even if run died while the GPU was pinned.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::plan::Level;
use crate::{Log, Paths, context, echo, read};

const SUFFIX: &str = ".power-control";

fn saved(paths: &Paths, card: &str) -> io::Result<PathBuf> {
    Ok(runtime(paths)?.join(format!("{card}{SUFFIX}")))
}

fn runtime(paths: &Paths) -> io::Result<&Path> {
    paths
        .runtime
        .as_deref()
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "RUNTIME_DIRECTORY is not set"))
}

fn control(paths: &Paths, card: &str) -> PathBuf {
    paths
        .sys
        .join("class/drm")
        .join(card)
        .join("device/power/control")
}

/// Pins runtime PM on for the card, saving its old value.
pub fn pin(paths: &Paths, card: &str, log: &mut dyn Log) -> io::Result<()> {
    let saved = saved(paths, card)?;
    if saved.exists() {
        return Ok(());
    }
    let control = control(paths, card);
    let old = read(&control)?;
    let mut tmp = saved.clone().into_os_string();
    tmp.push(".tmp");
    let tmp = PathBuf::from(tmp);
    echo(&tmp, &old)?;
    fs::rename(&tmp, &saved).map_err(context(saved.display()))?;
    echo(&control, "on")?;
    log.log(
        Level::Info,
        &format!("{card}: keeping runtime PM on (was {old})"),
    );
    Ok(())
}

/// Restores the runtime PM saved by [`pin`] for the card.
pub fn unpin(paths: &Paths, card: &str, log: &mut dyn Log) -> io::Result<()> {
    let saved = saved(paths, card)?;
    if !saved.exists() {
        return Ok(());
    }
    let old = read(&saved)?;
    let control = control(paths, card);
    // Keeps the saved value if it can't be restored, for the next try
    echo(&control, &old)?;
    fs::remove_file(&saved).map_err(context(saved.display()))?;
    log.log(
        Level::Info,
        &format!("{card}: restoring runtime PM to {old}"),
    );
    Ok(())
}

/// Restores the runtime PM of every card pinned by [`pin`]. Returns whether
/// every card was restored.
pub fn unpin_all(paths: &Paths, log: &mut dyn Log) -> bool {
    let entries = match runtime(paths)
        .and_then(|runtime| fs::read_dir(runtime).map_err(context(runtime.display())))
    {
        Ok(entries) => entries,
        Err(error) => {
            log.log(Level::Error, &error.to_string());
            return false;
        }
    };
    let mut cards: Vec<String> = entries
        .filter_map(|entry| {
            let name = entry.ok()?.file_name().into_string().ok()?;
            if name.starts_with('.') {
                return None;
            }
            Some(name.strip_suffix(SUFFIX)?.to_owned())
        })
        .collect();
    cards.sort();
    let mut ok = true;
    for card in &cards {
        if let Err(error) = unpin(paths, card, log) {
            log.log(Level::Error, &error.to_string());
            ok = false;
        }
    }
    ok
}
