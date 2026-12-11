//! Turn Bazel's ordered compile classpath into readable JAR paths for JDT.

use std::collections::{BTreeSet, HashMap};
use std::path::{Component, Path, PathBuf};

use crate::Result;

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Jar {
    pub class: PathBuf,
    pub source: Option<PathBuf>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct Output<'a> {
    class: &'a str,
    source: &'a str,
    source_target: &'a str,
}

pub(crate) struct Classpath<'a> {
    // Keep the owning target's order; a transitive set alone is not a classpath.
    compile: Vec<&'a str>,
    // A value of None records conflicting mappings for the same compile JAR.
    outputs: HashMap<&'a str, Option<Output<'a>>>,
}

impl<'a> Classpath<'a> {
    /// Read the graph's tab-separated records, returning None when the owner was not emitted.
    pub fn parse(graph: &'a str) -> Option<Self> {
        let mut classpath = Self {
            compile: Vec::new(),
            outputs: HashMap::new(),
        };
        let mut found_owner = false;

        // classpath.star emits an owner record even for a target with no dependencies.
        // Its jar records describe outputs across the graph, not additional classpath entries.
        for line in graph.lines() {
            if line == "owner" {
                found_owner = true;
            } else if let Some(path) = line.strip_prefix("compile\t") {
                classpath.compile.push(path);
            } else if let Some(record) = line.strip_prefix("jar\t") {
                let mut fields = record.split('\t');
                let (Some(compile), Some(class), Some(source), Some(source_target), None) = (
                    fields.next(),
                    fields.next(),
                    fields.next(),
                    fields.next(),
                    fields.next(),
                ) else {
                    continue;
                };
                let output = Some(Output {
                    class,
                    source,
                    source_target,
                });
                classpath
                    .outputs
                    .entry(compile)
                    .and_modify(|old| {
                        if *old != output {
                            *old = None
                        }
                    })
                    .or_insert(output);
            }
        }
        found_owner.then_some(classpath)
    }

    /// Match configured paths, not filenames shared by different targets or configurations.
    pub fn contains_compile_path(&self, path: &str) -> bool {
        self.compile.contains(&path)
    }

    /// Request only missing attachments for full classpath JARs that JDT can use.
    pub fn missing_source_targets(&self, execroot: &Path) -> BTreeSet<&'a str> {
        self.compile
            .iter()
            .filter_map(|compile| self.outputs.get(compile)?.as_ref())
            .filter(|output| {
                !output.source_target.is_empty()
                    && artifact(execroot, output.class).is_ok_and(|path| path.is_file())
                    && artifact(execroot, output.source).is_ok_and(|path| !path.is_file())
            })
            .map(|output| output.source_target)
            .collect()
    }

    /// Verify that the JARs exist and deduplicate them without changing compile order.
    pub fn materialized(&self, execroot: &Path) -> Result<Vec<Jar>> {
        let mut seen = BTreeSet::new();
        let mut jars = Vec::new();
        for compile in &self.compile {
            let jar = self.jar(execroot, compile)?;
            if seen.insert(jar.class.clone()) {
                jars.push(jar);
            }
        }
        Ok(jars)
    }

    /// Resolve one compile entry and attach source when Bazel has materialized it.
    fn jar(&self, execroot: &Path, compile: &str) -> Result<Jar> {
        let mut jar = Jar {
            class: artifact(execroot, compile)?,
            source: None,
        };
        // Bazel may compile against an interface JAR. Use the full class JAR
        // for decompilation only when Bazel identifies it and it is on disk.
        if let Some(Some(output)) = self.outputs.get(compile) {
            let full = artifact(execroot, output.class)?;
            if full.is_file() {
                jar.class = full;
                if !output.source.is_empty() {
                    jar.source =
                        Some(artifact(execroot, output.source)?).filter(|path| path.is_file());
                }
            }
        }
        if !jar.class.is_file() {
            return Err(format!("Bazel did not materialize {}", jar.class.display()).into());
        }
        Ok(jar)
    }
}

/// Anchor a relative Bazel artifact under the execution root, rejecting absolute paths and traversal.
fn artifact(execroot: &Path, path: &str) -> Result<PathBuf> {
    let path = Path::new(path);
    if path.as_os_str().is_empty() || !path.components().all(|c| matches!(c, Component::Normal(_)))
    {
        return Err(format!("Invalid Bazel artifact path: {}", path.display()).into());
    }
    Ok(execroot.join(path))
}

#[cfg(test)]
mod tests {
    use std::fs;

    use super::*;
    use crate::test_directory;

    /// Preserve compile order when a full JAR or source attachment is unavailable.
    #[test]
    fn keeps_compile_order_and_prefers_materialized_class_jars() {
        let root = test_directory("classpath");
        for file in ["api.jar", "api-sources.jar", "only-interface.jar"] {
            fs::write(root.join(file), "").unwrap();
        }
        // A dependency with no full JAR still contributes its interface JAR.
        let graph = "owner\njar\tapi-interface.jar\tapi.jar\tapi-sources.jar\t//:api-sources.jar\n\
                     compile\tapi-interface.jar\ncompile\tonly-interface.jar\ncompile\tapi-interface.jar";
        let jars = Classpath::parse(graph)
            .unwrap()
            .materialized(&root)
            .unwrap();
        assert_eq!(
            jars,
            [
                Jar {
                    class: root.join("api.jar"),
                    source: Some(root.join("api-sources.jar"))
                },
                Jar {
                    class: root.join("only-interface.jar"),
                    source: None
                },
            ]
        );
        let missing = Classpath::parse("owner\ncompile\tmissing.jar").unwrap();
        assert!(missing.materialized(&root).is_err());
        fs::remove_dir_all(root).unwrap();
    }

    /// Do not choose an arbitrary class JAR when Bazel supplies conflicting mappings.
    #[test]
    fn conflicting_full_jars_keep_the_original_compile_jar() {
        let root = test_directory("ambiguous-classpath");
        for file in ["api-interface.jar", "first.jar", "second.jar"] {
            fs::write(root.join(file), "").unwrap();
        }
        // Different configured targets can map the same interface JAR differently.
        let graph = "owner\njar\tapi-interface.jar\tfirst.jar\t\t\n\
                     jar\tapi-interface.jar\tsecond.jar\t\t\ncompile\tapi-interface.jar";
        let jars = Classpath::parse(graph)
            .unwrap()
            .materialized(&root)
            .unwrap();
        assert_eq!(
            jars,
            [Jar {
                class: root.join("api-interface.jar"),
                source: None
            }]
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn requests_missing_source_outputs_once_and_only_for_classpath_jars() {
        let root = test_directory("missing-sources");
        // Two binaries share one missing attachment; another source is already present.
        for file in [
            "api.jar",
            "variant.jar",
            "cached.jar",
            "cached-src.jar",
            "unused.jar",
        ] {
            fs::write(root.join(file), "").unwrap();
        }
        let graph = "owner\ncompile\tapi.jar\ncompile\tvariant.jar\ncompile\tcached.jar\n\
                     jar\tapi.jar\tapi.jar\tapi-src.jar\t@@maven//:api-src.jar\n\
                     jar\tvariant.jar\tvariant.jar\tapi-src.jar\t@@maven//:api-src.jar\n\
                     jar\tcached.jar\tcached.jar\tcached-src.jar\t//:cached-src.jar\n\
                     jar\tunused.jar\tunused.jar\tunused-src.jar\t//:unused-src.jar";
        let classpath = Classpath::parse(graph).unwrap();

        assert_eq!(
            classpath.missing_source_targets(&root),
            ["@@maven//:api-src.jar"].into()
        );
        fs::write(root.join("api-src.jar"), "").unwrap();
        assert!(classpath.missing_source_targets(&root).is_empty());
        fs::remove_dir_all(root).unwrap();
    }
}
