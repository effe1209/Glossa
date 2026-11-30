//! Diagnostics as JSON, on six fixtures whose output is kept as snapshots in
//! `tests/snapshots/`. To accept a deliberate change run the tests with
//! `UPDATE_SNAPSHOTS=1` and read the diff before keeping it.
//!
//! Messages that name a file print the machine's temporary folder; the snapshots show it
//! as `<root>` so they are the same everywhere.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

use glossa_typst_core::diagnostics::{collect, to_json, Diagnostic, Level};
use glossa_typst_core::packages::PackagesConfig;
use glossa_typst_core::{GlossaWorld, Packages};
use typst::diag::SourceDiagnostic;
use typst::syntax::DiagSpan;
use typst_layout::PagedDocument;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-diag-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&path).unwrap();
        TempDir(path.canonicalize().unwrap())
    }
    fn path(&self) -> &Path {
        &self.0
    }
    fn write(&self, rel: &str, contents: &str) {
        let path = self.0.join(rel);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, contents).unwrap();
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct Run {
    diagnostics: Vec<Diagnostic>,
    json: String,
}

/// Compiles `main.typ` of `project` (with `cache` as the package cache, network off) and
/// reads its diagnostics, with the temporary folders hidden.
fn run(project: &TempDir, cache: &TempDir) -> Run {
    let packages = Arc::new(Packages::new(PackagesConfig {
        cache_dir: cache.path().to_path_buf(),
        local_dir: None,
        allow_network: false,
    }));
    let world = GlossaWorld::new(project.path(), "main.typ").unwrap().with_packages(packages);
    let warned = typst::compile::<PagedDocument>(&world);
    let errors = match &warned.output {
        Ok(_) => Vec::new(),
        Err(errors) => errors.to_vec(),
    };
    let diagnostics = collect(&world, &errors, &warned.warnings);
    let json = to_json(&diagnostics, true)
        .replace(cache.path().to_str().unwrap(), "<cache>")
        .replace(project.path().to_str().unwrap(), "<root>");
    Run { diagnostics, json }
}

fn project_with(main: &str) -> (TempDir, TempDir) {
    let project = TempDir::new();
    project.write("main.typ", main);
    (project, TempDir::new())
}

fn snapshot(name: &str, json: &str) {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/snapshots").join(format!("{name}.json"));
    if std::env::var_os("UPDATE_SNAPSHOTS").is_some() {
        fs::write(&path, json).unwrap();
        return;
    }
    let expected = fs::read_to_string(&path)
        .unwrap_or_else(|_| panic!("no snapshot {}: run with UPDATE_SNAPSHOTS=1", path.display()));
    assert_eq!(json, expected, "snapshot {name} changed");
}

/// The text a diagnostic's byte range covers, read from the file it names.
fn covered_text(project: &TempDir, cache: &TempDir, d: &Diagnostic) -> String {
    let l = d.location.as_ref().expect("has a location");
    let path = match &l.package {
        None => project.path().join(&l.file),
        Some(spec) => {
            let (namespace, rest) = spec.trim_start_matches('@').split_once('/').unwrap();
            let (name, version) = rest.split_once(':').unwrap();
            cache.path().join(namespace).join(name).join(version).join(&l.file)
        }
    };
    let text = fs::read_to_string(path).unwrap();
    text.get(l.start..l.end)
        .unwrap_or_else(|| panic!("{}..{} is not on character boundaries of {}", l.start, l.end, l.file))
        .to_string()
}

// MARK: - The six snapshots

#[test]
fn a_syntax_error() {
    let (project, cache) = project_with("= Title\n#let x = (1, 2\n");
    let run = run(&project, &cache);
    assert_eq!(run.diagnostics.len(), 1);
    assert_eq!(run.diagnostics[0].level, Level::Error);
    assert_eq!(covered_text(&project, &cache, &run.diagnostics[0]), "(");
    snapshot("syntax_error", &run.json);
}

#[test]
fn a_type_error_after_accents_and_emoji_counts_bytes_not_characters() {
    let source = "// è😀 café\n#let a = 1 + \"x\"\n";
    let (project, cache) = project_with(source);
    let run = run(&project, &cache);
    let d = &run.diagnostics[0];
    assert_eq!(covered_text(&project, &cache, d), "1 + \"x\"");
    let location = d.location.as_ref().unwrap();
    let characters = source[..location.start].chars().count();
    assert!(location.start > characters, "{} bytes before the error but only {} characters", location.start, characters);
    snapshot("type_error_non_ascii", &run.json);
}

#[test]
fn a_warning_that_does_not_stop_the_document() {
    let (project, cache) = project_with("#set text(font: \"NoSuchFontFamily\")\nStill compiles.\n");
    let run = run(&project, &cache);
    assert!(!run.diagnostics.is_empty());
    assert!(run.diagnostics.iter().all(|d| d.level == Level::Warning));
    assert_eq!(covered_text(&project, &cache, &run.diagnostics[0]), "\"NoSuchFontFamily\"");
    snapshot("warning_only", &run.json);
}

#[test]
fn an_error_in_an_included_file_points_into_that_file() {
    let project = TempDir::new();
    project.write("main.typ", "= Book\n#include \"chapters/one.typ\"\n");
    project.write("chapters/one.typ", "Chapter one\n#let broken = 1 + \"two\"\n");
    let cache = TempDir::new();
    let run = run(&project, &cache);
    let d = &run.diagnostics[0];
    assert_eq!(d.location.as_ref().unwrap().file, "chapters/one.typ");
    assert_eq!(covered_text(&project, &cache, d), "1 + \"two\"");
    snapshot("error_in_included_file", &run.json);
}

#[test]
fn a_missing_file() {
    let (project, cache) = project_with("#image(\"assets/nope.png\")\n");
    let run = run(&project, &cache);
    assert_eq!(covered_text(&project, &cache, &run.diagnostics[0]), "\"assets/nope.png\"");
    assert!(run.json.contains("<root>"), "the machine's folder is hidden");
    snapshot("missing_file", &run.json);
}

#[test]
fn an_error_inside_a_package_names_the_package_and_traces_the_call() {
    let project = TempDir::new();
    project.write("main.typ", "#import \"@preview/demo:1.0.0\": boom\n#boom()\n");
    let cache = TempDir::new();
    cache.write("preview/demo/1.0.0/typst.toml", "[package]\nname = \"demo\"\nversion = \"1.0.0\"\nentrypoint = \"lib.typ\"\n");
    cache.write("preview/demo/1.0.0/lib.typ", "#let boom() = 1 + \"x\"\n");
    let run = run(&project, &cache);
    let d = &run.diagnostics[0];
    let location = d.location.as_ref().unwrap();
    assert_eq!(location.package.as_deref(), Some("@preview/demo:1.0.0"));
    assert_eq!(location.file, "lib.typ");
    assert!(!d.trace.is_empty(), "the call from main.typ is part of the trace");
    assert!(d.trace.iter().any(|t| t.location.as_ref().is_some_and(|l| l.package.is_none() && l.file == "main.typ")));
    snapshot("error_inside_package", &run.json);
}

// MARK: - Properties that must hold for any diagnostic

#[test]
fn byte_ranges_always_fall_on_character_boundaries_and_inside_the_file() {
    let sources = [
        "é😀 #let a = 1 + \"ü\"\n",
        "日本語のテキスト\n#let b = (1,\n",
        "#let c = \"😀😀😀\" + 1\n",
        "line one\r\nline two\r\n#let d = 1 + \"x\"\r\n",
    ];
    for source in sources {
        let (project, cache) = project_with(source);
        let run = run(&project, &cache);
        assert!(!run.diagnostics.is_empty(), "{source:?}");
        for d in &run.diagnostics {
            let l = d.location.as_ref().unwrap();
            assert!(l.start <= l.end && l.end <= source.len(), "{source:?}: {l:?}");
            let _ = covered_text(&project, &cache, d); // panics off a boundary
        }
    }
}

#[test]
fn errors_come_before_warnings_and_a_detached_span_has_no_location() {
    let project = TempDir::new();
    let world = GlossaWorld::new(project.path(), "main.typ").unwrap();
    let error = SourceDiagnostic::error(DiagSpan::detached(), "an error");
    let warning = SourceDiagnostic::warning(DiagSpan::detached(), "a warning");
    let all = collect(&world, &[error], &[warning]);
    assert_eq!(all.iter().map(|d| d.level).collect::<Vec<_>>(), [Level::Error, Level::Warning]);
    assert!(all.iter().all(|d| d.location.is_none()));
}

#[test]
fn the_json_has_no_machine_specific_paths_and_carries_a_version() {
    let (project, cache) = project_with("#image(\"nope.png\")\n");
    let run = run(&project, &cache);
    assert!(run.json.starts_with("{\n  \"version\": 1,"));
    assert!(!run.json.contains(project.path().to_str().unwrap()));
}
