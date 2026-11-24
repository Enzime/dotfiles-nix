//! Command-line parsing.

pub const USAGE: &str = "\
Usage: ddc-hotplug run <connector>=<input>...
       ddc-hotplug restore <connector>...
";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Command {
    /// Each connector with the input source (VCP 0x60) it expects.
    Run(Vec<(String, u8)>),
    Restore(Vec<String>),
}

/// Parses the arguments (without the program name). `None` means the usage
/// text should be printed.
pub fn parse<I, S>(args: I) -> Option<Command>
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    let mut args = args.into_iter();
    match args.next()?.as_ref() {
        "run" => {
            let mut connectors: Vec<(String, u8)> = Vec::new();
            for arg in args {
                let (connector, input) = arg.as_ref().split_once('=')?;
                let input = parse_input(input)?;
                // A connector given twice expects the last input
                match connectors.iter_mut().find(|(c, _)| c == connector) {
                    Some((_, expected)) => *expected = input,
                    None => connectors.push((connector.to_owned(), input)),
                }
            }
            Some(Command::Run(connectors))
        }
        "restore" => Some(Command::Restore(
            args.map(|arg| arg.as_ref().to_owned()).collect(),
        )),
        _ => None,
    }
}

/// Parses an input source in decimal or `0x` hex.
fn parse_input(input: &str) -> Option<u8> {
    match input.strip_prefix("0x") {
        Some(hex) => u8::from_str_radix(hex, 16).ok(),
        None => input.parse().ok(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn run() {
        assert_eq!(
            parse(["run", "card1-DP-1=15", "card1-DP-3=0x0f"]),
            Some(Command::Run(vec![
                ("card1-DP-1".into(), 0x0f),
                ("card1-DP-3".into(), 0x0f),
            ]))
        );
    }

    #[test]
    fn run_without_connectors_idles() {
        assert_eq!(parse(["run"]), Some(Command::Run(vec![])));
    }

    #[test]
    fn run_repeated_connector_keeps_the_last_input() {
        assert_eq!(
            parse(["run", "card1-DP-1=15", "card1-DP-1=17"]),
            Some(Command::Run(vec![("card1-DP-1".into(), 17)]))
        );
    }

    #[test]
    fn run_rejects_bad_connectors() {
        assert_eq!(parse(["run", "card1-DP-1"]), None);
        assert_eq!(parse(["run", "card1-DP-1="]), None);
        assert_eq!(parse(["run", "card1-DP-1=256"]), None);
        assert_eq!(parse(["run", "card1-DP-1=0xzz"]), None);
    }

    #[test]
    fn restore() {
        assert_eq!(
            parse(["restore", "card1-DP-1", "card1-DP-3"]),
            Some(Command::Restore(vec![
                "card1-DP-1".into(),
                "card1-DP-3".into()
            ]))
        );
        assert_eq!(parse(["restore"]), Some(Command::Restore(vec![])));
    }

    #[test]
    fn usage() {
        assert_eq!(parse::<_, &str>([]), None);
        assert_eq!(parse(["stop"]), None);
        assert_eq!(parse(["--help"]), None);
    }
}
