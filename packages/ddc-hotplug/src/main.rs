//! Usage: ddc-hotplug run <connector>=<input>...
//!        ddc-hotplug restore <connector>...
//!
//! run forces a DRM connector off while its monitor reports (over DDC/CI)
//! an input source other than <input>, so everything sees an unplug.
//!
//! restore puts each <connector> back to detect and restores the runtime
//! PM of every GPU run pinned, for ExecStopPost.

mod cli;

use std::process::ExitCode;

use ddc_hotplug::daemon::{self, Daemon};
use ddc_hotplug::ddc::I2c;
use ddc_hotplug::{Paths, Stdio};

fn main() -> ExitCode {
    let args = std::env::args_os()
        .skip(1)
        .map(|arg| arg.to_string_lossy().into_owned());
    let Some(command) = cli::parse(args) else {
        eprint!("{}", cli::USAGE);
        return ExitCode::from(2);
    };
    let paths = Paths::from_env();

    match command {
        // SIGTERM kills run outright, which systemd counts as a clean
        // stop, and ExecStopPost restores everything
        cli::Command::Run(connectors) => {
            let Some(daemon) = Daemon::start(paths, I2c, Stdio, &connectors) else {
                return ExitCode::FAILURE;
            };
            daemon.run()
        }
        cli::Command::Restore(connectors) => {
            if daemon::restore(&paths, &mut Stdio, connectors.iter().map(String::as_str)) {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            }
        }
    }
}
