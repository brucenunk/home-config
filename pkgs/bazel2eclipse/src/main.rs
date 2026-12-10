//! Prepare an Eclipse Java project directly from a Bazel compile classpath.

mod bazel;
mod classpath;
mod eclipse;
mod workspace;

use std::env;
use std::path::Path;
use std::process::{Command, ExitCode, Stdio};

use bazel::Bazel;
use workspace::{Workspace, path_text};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
const USAGE: &str = "Usage: bazel2eclipse SOURCE.java [--target //package:target] [--bazel PROGRAM]\n\
    PROGRAM defaults to bazel on PATH. Relative executable paths start at the checkout root.";

struct Options<'a> {
    source: &'a Path,
    target: Option<&'a str>,
    bazel: &'a Path,
}

/// Report failures on stderr and return a nonzero status to Emacs.
fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("bazel2eclipse: {error}");
            ExitCode::FAILURE
        }
    }
}

/// Print help or prepare a source file using the requested Bazel executable.
fn run() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    if args == ["--help"] {
        println!("{USAGE}");
        return Ok(());
    }
    prepare(parse_options(&args)?)
}

/// Parse build options following the source path, rejecting duplicates and missing values.
fn parse_options(args: &[String]) -> Result<Options<'_>> {
    let Some((source, flags)) = args.split_first() else {
        return Err(USAGE.into());
    };
    let mut target = None;
    let mut bazel = None;
    for pair in flags.chunks(2) {
        match pair {
            [flag, value] if flag == "--target" && target.is_none() && !value.is_empty() => {
                target = Some(value.as_str());
            }
            [flag, value] if flag == "--bazel" && bazel.is_none() && !value.is_empty() => {
                bazel = Some(Path::new(value));
            }
            _ => return Err(USAGE.into()),
        }
    }
    Ok(Options {
        source: Path::new(source),
        target,
        bazel: bazel.unwrap_or(Path::new("bazel")),
    })
}

/// Build the requested dependencies and report when JDT can import the project.
fn prepare(options: Options<'_>) -> Result<()> {
    let workspace = Workspace::discover(options.source)?;
    let project_name = workspace.project_name()?;
    let project_path = path_text(&workspace.project)?;

    // Refuse foreign metadata before spending time in Bazel.
    eclipse::check_writable(&workspace.project)?;
    let jars =
        Bazel::new(&workspace.root, options.bazel)?.prepare(&workspace.source, options.target)?;
    let changed = eclipse::write(&workspace.project, &jars, project_name)?;

    // Emacs waits for both success and this record before connecting JDT.
    eprintln!("{} jars for {project_name}", jars.len());
    let state = if changed { "changed" } else { "unchanged" };
    println!("ready\t{state}\t{project_path}");
    Ok(())
}

/// Collect stdout for parsing while streaming diagnostics to the caller's log.
fn capture(command: &mut Command) -> Result<String> {
    let output = command.stderr(Stdio::inherit()).output()?;
    if !output.status.success() {
        return Err(format!("{command:?} failed ({})", output.status).into());
    }
    Ok(String::from_utf8(output.stdout)?)
}

#[cfg(test)]
/// Give each test a separate directory even when tests run concurrently.
fn test_directory(test: &str) -> std::path::PathBuf {
    let dir = env::temp_dir().join(format!("bazel2eclipse-{test}-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    dir
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Use PATH by default and let a caller opt into a checkout wrapper.
    #[test]
    fn parses_bazel_override_and_target() {
        let args = ["src/Main.java".to_owned()];
        assert_eq!(parse_options(&args).unwrap().bazel, Path::new("bazel"));

        let args = [
            "src/Main.java",
            "--bazel",
            "tools/bazel",
            "--target",
            "//:main",
        ]
        .map(str::to_owned);
        let options = parse_options(&args).unwrap();
        assert_eq!(options.bazel, Path::new("tools/bazel"));
        assert_eq!(options.target, Some("//:main"));
        assert!(parse_options(&args[..2]).is_err());
    }
}
