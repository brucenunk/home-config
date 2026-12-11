//! Ask Bazel which target owns the source and materialize its Java dependencies.

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::classpath::{Classpath, Jar};
use crate::workspace::path_text;
use crate::{Result, capture};

const DEPENDENCY_OUTPUTS: &str = r#"
str(target.label)
if [k for k in (providers(target) or {}) if k == "JavaInfo" or k.endswith("%JavaInfo")]
else "\n".join(["output\t" + str(target.label) + "\t" + f.path for f in target.files.to_list()])
"#;

pub(crate) struct Bazel<'a> {
    root: &'a Path,
    program: PathBuf,
}

impl<'a> Bazel<'a> {
    /// Find a workspace and resolve its configured Bazel without guessing a wrapper.
    pub fn new(root: &'a Path, program: &Path) -> Result<Self> {
        if !["MODULE.bazel", "WORKSPACE.bazel", "WORKSPACE"]
            .iter()
            .any(|marker| root.join(marker).is_file())
        {
            return Err("No Bazel workspace found at the Git root".into());
        }
        // Leave a bare name to PATH, but resolve a relative executable path
        // ourselves: Command's relative path and current_dir interaction is platform-specific.
        let program = if !program.is_absolute() && program.components().count() > 1 {
            root.join(program)
        } else {
            program.to_path_buf()
        };
        Ok(Self { root, program })
    }

    /// Resolve the owner (unless explicitly supplied) and return its on-disk compile classpath.
    pub fn prepare(
        &self,
        source: &Path,
        target: Option<&str>,
        fetch_sources: bool,
    ) -> Result<Vec<Jar>> {
        let target = match target {
            Some(label) if local_label(label) => label.to_owned(),
            Some(_) => return Err("Expected an explicit target label //package:target".into()),
            None => self.owner(&source_label(self.root, source)?)?,
        };

        eprintln!("Reading the Bazel classpath for {target}");
        let graph = self.query_classpath(&target, fetch_sources)?;
        let classpath = Classpath::parse(&graph)
            .ok_or_else(|| format!("{target} did not expose a Java compile classpath"))?;
        self.materialize_dependencies(&target, &classpath)?;
        let execroot = self.execution_root()?;
        if fetch_sources && let Err(error) = self.materialize_sources(&classpath, &execroot) {
            eprintln!("Warning: Bazel source fetch failed: {error}");
        }
        classpath.materialized(&execroot)
    }

    /// Start each invocation at the checkout root, regardless of the source directory.
    fn command(&self) -> Command {
        let mut command = Command::new(&self.program);
        command.current_dir(self.root);
        command
    }

    /// Require a unique production rule for the source label; never guess among consumers.
    fn owner(&self, source: &str) -> Result<String> {
        // Look for a direct production owner inside the same Bazel package.
        // Walking reverse dependencies would also match consumers of the library.
        let query = format!(
            r#"attr("testonly", "0", kind("^java_(library|binary) rule$", same_pkg_direct_rdeps({source:?})))"#
        );
        let targets = labels(&capture(self.command().args([
            "query",
            "--noshow_progress",
            "--output=label",
            &query,
        ]))?);
        match targets.len() {
            1 => Ok(targets.into_iter().next().unwrap()),
            0 => Err(format!(
                "No direct production Java target owns {source}; use --target to override"
            )
            .into()),
            _ => Err(format!(
                "Multiple production Java targets own {source}: {}; use --target to override",
                targets.into_iter().collect::<Vec<_>>().join(", "),
            )
            .into()),
        }
    }

    /// Read the target's compile order and the configured graph's JAR mappings.
    fn query_classpath(&self, target: &str, fetch_sources: bool) -> Result<String> {
        // cquery sees the configured graph (including select()). Query the
        // closure to map interface JARs back to their producing Java outputs.
        let expression = include_str!("classpath.star")
            .replace(
                "__FETCH_SOURCES__",
                if fetch_sources { "True" } else { "False" },
            )
            .replace("__OWNER__", &format!("{target:?}"))
            .replace(
                "__CANONICAL_OWNER__",
                &format!("{:?}", format!("@@{target}")),
            );
        capture(self.command().args([
            "cquery",
            &format!("deps({target:?})"),
            "--noshow_progress",
            "--output=starlark",
            &format!("--starlark:expr={expression}"),
        ]))
    }

    /// Make the selected target's Java dependencies available locally without building the target.
    fn materialize_dependencies(&self, target: &str, classpath: &Classpath<'_>) -> Result<()> {
        // Include generated JARs supplied by non-Java rules, but not unrelated resources.
        let outputs = capture(self.command().args([
            "cquery",
            &format!("labels(deps, {target:?}) + labels(exports, {target:?})"),
            "--noshow_progress",
            "--output=starlark",
            &format!("--starlark:expr=({DEPENDENCY_OUTPUTS})"),
        ]))?;
        let direct = dependency_labels(&outputs, classpath);
        if direct.is_empty() {
            return Ok(());
        }
        eprintln!(
            "Materializing {} direct Java dependencies without building {target}",
            direct.len()
        );
        // JDT reads from disk, so even a remote cache hit must fetch the outputs.
        let status = self
            .command()
            .args([
                "build",
                "--noshow_progress",
                "--remote_download_outputs=all",
            ])
            .args(direct)
            .status()?;
        if !status.success() {
            return Err(format!("Bazel dependency build failed ({status})").into());
        }
        Ok(())
    }

    /// Fetch just the missing source outputs, keeping successful attachments on partial failure.
    fn materialize_sources(&self, classpath: &Classpath<'_>, execroot: &Path) -> Result<()> {
        let targets = classpath.missing_source_targets(execroot);
        if targets.is_empty() {
            return Ok(());
        }
        eprintln!("Materializing {} Java source JARs", targets.len());
        let status = self
            .command()
            .args([
                "build",
                "--noshow_progress",
                "--remote_download_outputs=all",
                "--keep_going",
            ])
            .args(targets)
            .status()?;
        if !status.success() {
            return Err(format!("Bazel source build failed ({status})").into());
        }
        Ok(())
    }

    /// Find the directory relative to which Bazel reports its artifact paths.
    fn execution_root(&self) -> Result<PathBuf> {
        let info = capture(
            self.command()
                .args(["info", "execution_root", "--noshow_progress"]),
        )?;
        // The wrapper can print status lines before the value we asked for.
        info.lines()
            .rev()
            .find(|line| line.starts_with('/'))
            .map(PathBuf::from)
            .ok_or_else(|| "Missing Bazel execution root".into())
    }
}

/// Keep Java dependencies and non-Java targets that supply a compile-classpath file.
fn dependency_labels(output: &str, classpath: &Classpath<'_>) -> BTreeSet<String> {
    let mut direct = labels(output);
    for line in output.lines() {
        if let Some((label, path)) = line
            .strip_prefix("output\t")
            .and_then(|r| r.split_once('\t'))
            && classpath.contains_compile_path(path)
        {
            direct.extend(labels(label));
        }
    }
    direct
}

/// Turn the file into a Bazel label relative to the nearest BUILD package.
fn source_label(root: &Path, source: &Path) -> Result<String> {
    let package = source
        .ancestors()
        .take_while(|path| path.starts_with(root))
        .find(|path| path.join("BUILD.bazel").is_file() || path.join("BUILD").is_file())
        .ok_or("No Bazel package owns this file")?;
    Ok(format!(
        "//{}:{}",
        path_text(package.strip_prefix(root)?)?,
        path_text(source.strip_prefix(package)?)?
    ))
}

/// Check the shape of a checkout-local target override before passing it to Bazel.
fn local_label(label: &str) -> bool {
    label.starts_with("//")
        && label.split_once(':').is_some()
        && !label.contains(['\t', '\r', '\n', ' ', '\\', '"'])
}

/// Collect target labels from stdout, omitting wrapper chatter and duplicates.
fn labels(output: &str) -> BTreeSet<String> {
    output
        .lines()
        .map(str::trim)
        .filter(|line| {
            !line.contains(char::is_whitespace)
                && (line.starts_with("//") || (line.starts_with('@') && line.contains("//")))
                && line.contains(':')
        })
        .map(|line| {
            // Normalize the main repository only. Keep canonical external labels.
            line.strip_prefix("@@//")
                .map_or_else(|| line.to_owned(), |label| format!("//{label}"))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::os::unix::fs::PermissionsExt;

    use super::*;
    use crate::test_directory;

    #[test]
    fn selects_non_java_dependencies_by_configured_output_path() {
        // The owner compiles against a Java library and a generated JAR, but not a runtime resource.
        let graph = "owner\ncompile\tbazel-out/target/bin/lib-ijar.jar\n\
                     compile\tbazel-out/target/bin/templates.jar";
        let deps = "@@//app:lib\n\
                    output\t@@//app:templates\tbazel-out/target/bin/templates.jar\n\
                    output\t@@//app:templates\tbazel-out/target/bin/templates-index\n\
                    output\t//app:tool\tbazel-out/exec/bin/templates.jar\n\
                    output\t//app:resources\tbazel-out/target/bin/resources.jar";

        let selected = dependency_labels(deps, &Classpath::parse(graph).unwrap());

        assert_eq!(
            selected,
            ["//app:lib".into(), "//app:templates".into()].into()
        );
    }

    #[test]
    fn fetches_missing_sources_in_one_optional_best_effort_build() {
        // Model a dependency build that doesn't fetch sources, and a partially failing source batch.
        let root = test_directory("fetch-sources");
        let wrapper = root.join("bazel");
        fs::write(root.join("MODULE.bazel"), "").unwrap();
        fs::write(root.join("reject-second-source"), "").unwrap();
        fs::write(
            &wrapper,
            r#"#!/bin/sh
case "$1:$2" in
    cquery:deps*)
        printf 'owner\ncompile\ta.jar\ncompile\tb.jar\n'
        printf 'jar\ta.jar\ta.jar\ta-src.jar\t@@maven//:a-src.jar\n'
        printf 'jar\tb.jar\tb.jar\tb-src.jar\t@@maven//:b-src.jar\n'
        ;;
    cquery:*) printf '//:lib\n' ;;
    info:execution_root) pwd ;;
    build:*)
        printf '%s\n' "$*" >>build.log
        for arg do
            case "$arg" in
                //:lib) touch a.jar b.jar ;;
                @@maven//:a-src.jar) touch a-src.jar ;;
                @@maven//:b-src.jar)
                    test ! -f reject-second-source || exit 1
                    touch b-src.jar ;;
            esac
        done
        ;;
    *) exit 1 ;;
esac
"#,
        )
        .unwrap();
        fs::set_permissions(&wrapper, fs::Permissions::from_mode(0o700)).unwrap();
        let bazel = Bazel::new(&root, &wrapper).unwrap();
        let source = root.join("App.java");

        // Default setup avoids the source build. Opt-in keeps a partial success and retries only
        // the missing artifact next time. Once both are on disk, it skips the extra build again.
        let default = bazel.prepare(&source, Some("//:app"), false).unwrap();
        let partial = bazel.prepare(&source, Some("//:app"), true).unwrap();
        fs::remove_file(root.join("reject-second-source")).unwrap();
        let complete = bazel.prepare(&source, Some("//:app"), true).unwrap();
        let cached = bazel.prepare(&source, Some("//:app"), true).unwrap();

        assert!(default.iter().all(|jar| jar.source.is_none()));
        assert_eq!(partial[0].source, Some(root.join("a-src.jar")));
        assert_eq!(partial[1].source, None);
        assert_eq!(complete[1].source, Some(root.join("b-src.jar")));
        assert_eq!(cached, complete);
        let log = fs::read_to_string(root.join("build.log")).unwrap();
        let sources: Vec<_> = log
            .lines()
            .filter(|line| line.contains("--keep_going"))
            .collect();
        assert_eq!(sources.len(), 2);
        assert!(sources[0].ends_with("@@maven//:a-src.jar @@maven//:b-src.jar"));
        assert!(!sources[1].contains("a-src.jar"));
        assert!(sources[1].ends_with("@@maven//:b-src.jar"));
        fs::remove_dir_all(root).unwrap();
    }

    /// Only use a workspace-local wrapper when the caller explicitly asks for it.
    #[test]
    fn resolves_a_relative_bazel_override_without_guessing() {
        let root = test_directory("bazel-program");
        assert!(Bazel::new(&root, Path::new("bazel")).is_err());
        fs::write(root.join("MODULE.bazel"), "").unwrap();
        fs::create_dir(root.join("tools")).unwrap();
        let wrapper = root.join("tools/bazel");
        fs::write(&wrapper, "").unwrap();
        assert_eq!(
            Bazel::new(&root, Path::new("bazel")).unwrap().program,
            Path::new("bazel")
        );
        assert_eq!(
            Bazel::new(&root, Path::new("tools/bazel")).unwrap().program,
            wrapper
        );
        assert_eq!(Bazel::new(&root, &wrapper).unwrap().program, wrapper);
        fs::remove_dir_all(root).unwrap();
    }
}
