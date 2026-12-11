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
    pub fn prepare(&self, source: &Path, target: Option<&str>) -> Result<Vec<Jar>> {
        let target = match target {
            Some(label) if local_label(label) => label.to_owned(),
            Some(_) => return Err("Expected an explicit target label //package:target".into()),
            None => self.owner(&source_label(self.root, source)?)?,
        };

        eprintln!("Reading the Bazel classpath for {target}");
        let graph = self.query_classpath(&target)?;
        let classpath = Classpath::parse(&graph)
            .ok_or_else(|| format!("{target} did not expose a Java compile classpath"))?;
        self.materialize_dependencies(&target, &classpath)?;
        classpath.materialized(&self.execution_root()?)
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
    fn query_classpath(&self, target: &str) -> Result<String> {
        // cquery sees the configured graph (including select()). Query the
        // closure to map interface JARs back to their producing Java outputs.
        let expression = include_str!("classpath.star")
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
