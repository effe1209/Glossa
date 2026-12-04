//! What typing can complete, on real worlds. Offsets are bytes.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use glossa_typst_core::autocomplete::{complete, to_json};
use glossa_typst_core::GlossaWorld;
use typst_ide::{Completion, CompletionKind};

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-complete-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&path).unwrap();
        TempDir(path.canonicalize().unwrap())
    }
    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Completions at the `|` in `fixture`, with the unsaved text as the world's overlay.
fn at(fixture: &str) -> Option<(usize, Vec<Completion>)> {
    let project = TempDir::new();
    let offset = fixture.find('|').expect("a | marks the cursor");
    let text = fixture.replace('|', "");
    fs::write(project.path().join("main.typ"), "").unwrap();
    let world = GlossaWorld::new(project.path(), "main.typ").unwrap();
    world.set_overlay("main.typ", &text).unwrap();
    complete(&world, None, "main.typ", offset, false)
}

fn labels(result: &Option<(usize, Vec<Completion>)>) -> Vec<String> {
    result.as_ref().map(|(_, v)| v.iter().map(|c| c.label.to_string()).collect()).unwrap_or_default()
}

#[test]
fn functions_after_a_hash() {
    let result = at("#hea|");
    let (from, items) = result.as_ref().expect("completions after #hea");
    assert_eq!(*from, 1, "the replaced text starts after the #");
    let heading = items.iter().find(|c| c.label == "heading").expect("heading is offered");
    assert_eq!(heading.kind, CompletionKind::Func);
}

#[test]
fn parameters_inside_a_call() {
    let result = at("#text(si|)");
    let (from, items) = result.as_ref().expect("completions in a call");
    assert_eq!(*from, 6);
    let size = items.iter().find(|c| c.label == "size").expect("the size parameter is offered");
    assert_eq!(size.kind, CompletionKind::Param);
}

#[test]
fn math_has_functions_and_symbols() {
    let result = at("$ su| $");
    let names = labels(&result);
    assert!(names.iter().any(|n| n == "sum"), "{names:?}");
    let arrows = at("$ arro| $");
    let symbol = arrows.as_ref().expect("symbols in math").1.iter().find(|c| matches!(c.kind, CompletionKind::Symbol(_)));
    assert!(symbol.is_some());
}

#[test]
fn only_what_matches_what_was_typed_is_offered() {
    let names = labels(&at("#hea|"));
    assert!(names.iter().all(|n| n.to_lowercase().contains("hea")), "{names:?}");
    assert_eq!(names.first().map(String::as_str), Some("heading"), "prefix matches come first: {names:?}");
    let upper = labels(&at("#HEA|"));
    assert!(upper.iter().any(|n| n == "heading"), "case does not matter");
    let math = labels(&at("$ su| $"));
    assert!(math.len() < 40, "the math list is narrowed too: {}", math.len());
    let all = labels(&at("#|"));
    assert!(all.len() > 100, "nothing typed keeps everything: {}", all.len());
}

#[test]
fn nothing_in_plain_text() {
    assert!(labels(&at("just some words|")).is_empty());
}

#[test]
fn unsaved_text_is_what_is_completed() {
    // The file on disk is empty; the overlay holds the `#let` the completion must see.
    let result = at("#let mycolor = red\n#set text(fill: myc|)");
    assert!(labels(&result).iter().any(|n| n == "mycolor"));
}

#[test]
fn bad_offsets_and_files_give_nothing() {
    let project = TempDir::new();
    fs::write(project.path().join("main.typ"), "é#he").unwrap();
    let world = GlossaWorld::new(project.path(), "main.typ").unwrap();
    assert!(complete(&world, None, "main.typ", 1, false).is_none(), "inside a multi-byte character");
    assert!(complete(&world, None, "main.typ", 99, false).is_none(), "past the end");
    assert!(complete(&world, None, "missing.typ", 0, false).is_none(), "an unreadable file");
}

#[test]
fn json_shape() {
    assert_eq!(to_json(None, false), r#"{"version":1,"completions":null}"#);
    let result = at("#hea|");
    let json = to_json(result.as_ref(), false);
    assert!(json.starts_with(r#"{"version":1,"completions":{"from":1,"items":[{"kind":"#), "{json}");
    assert!(json.contains(r#""label":"heading""#));
}
