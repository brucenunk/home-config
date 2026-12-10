//! Locate the checkout and the project whose Java sources JDT should import.

use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::{Result, capture};

pub(crate) const JAVA_SOURCE_ROOT: &str = "src/main/java";

pub(crate) struct Workspace {
    pub root: PathBuf,
    pub project: PathBuf,
    pub source: PathBuf,
}

impl Workspace {
    /// Canonicalize the source path and locate its Git checkout and Java project.
    pub fn discover(source: &Path) -> Result<Self> {
        let source = source.canonicalize()?;
        if source.extension() != Some(OsStr::new("java")) || !source.is_file() {
            return Err("Expected a Java source file".into());
        }

        let root = capture(
            Command::new("git")
                .args(["rev-parse", "--show-toplevel"])
                .current_dir(source.parent().ok_or("Source has no parent directory")?),
        )?;
        let root = Path::new(root.trim_end()).canonicalize()?;
        let project = project_root(&root, &source)?;
        Ok(Self {
            root,
            project,
            source,
        })
    }

    /// Use the directory name as the Eclipse project name and log label.
    pub fn project_name(&self) -> Result<&str> {
        path_text(Path::new(
            self.project.file_name().ok_or("Project has no name")?,
        ))
    }
}

/// Find the nearest `src/main/java` project in the current Git checkout.
fn project_root(root: &Path, source: &Path) -> Result<PathBuf> {
    // The source layout determines the project scope. The checkout root can
    // itself be a Java project, but we must not write outside the checkout.
    let java_root = source
        .ancestors()
        .take_while(|path| path.starts_with(root))
        .find(|path| {
            path.strip_prefix(root)
                .is_ok_and(|relative| relative.ends_with(JAVA_SOURCE_ROOT))
        })
        .ok_or("Expected a production Java file in src/main/java")?;
    let project = java_root
        .ancestors()
        .nth(Path::new(JAVA_SOURCE_ROOT).components().count())
        .ok_or("Missing Java project root")?;
    Ok(project.to_path_buf())
}

/// Check that a path fits in one UTF-8 field of the Bazel/Emacs records.
pub(crate) fn path_text(path: &Path) -> Result<&str> {
    let text = path.to_str().ok_or("Expected a UTF-8 path")?;
    if text.contains(['\n', '\r', '\t']) {
        return Err(format!("Unsupported whitespace in path: {}", path.display()).into());
    }
    Ok(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Support nested and checkout-root projects without crossing the checkout boundary.
    #[test]
    fn finds_standard_java_layout_inside_the_checkout() {
        let root = Path::new("/checkout");
        assert_eq!(
            project_root(
                root,
                Path::new("/checkout/tools/app/src/main/java/pkg/Foo.java")
            )
            .unwrap(),
            Path::new("/checkout/tools/app"),
        );
        assert_eq!(
            project_root(root, Path::new("/checkout/src/main/java/Foo.java")).unwrap(),
            root
        );
        assert!(project_root(root, Path::new("/checkout/app/src/test/java/FooTest.java")).is_err());
        assert!(
            project_root(
                Path::new("/checkout/src"),
                Path::new("/checkout/src/main/java/Foo.java")
            )
            .is_err()
        );
    }
}
