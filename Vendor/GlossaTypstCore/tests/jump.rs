//! Going between the preview and the source, through real compilations.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use glossa_typst_core::jump::{from_click, from_cursor, JumpTarget};
use glossa_typst_core::GlossaWorld;
use typst_layout::PagedDocument;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-jump-test-{}-{}",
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

const PAGE: &str = "#set page(width: 10cm, height: 6cm, margin: 1cm)\n#set text(size: 12pt)\n";

fn compile(world: &GlossaWorld) -> PagedDocument {
    typst::compile::<PagedDocument>(world).output.expect("the fixture compiles")
}

fn world(project: &TempDir, main: &str) -> GlossaWorld {
    project.write("main.typ", main);
    GlossaWorld::new(project.path(), "main.typ").unwrap()
}

/// Cursor to preview and back: the preview point of `needle`'s first byte, then a click just
/// inside the text there. Returns what that click leads to.
fn round_trip(world: &GlossaWorld, doc: &PagedDocument, file: &str, source: &str, needle: &str) -> JumpTarget {
    let offset = source.find(needle).unwrap_or_else(|| panic!("{needle:?} is not in the source"));
    let positions = from_cursor(world, doc, file, offset);
    assert!(!positions.is_empty(), "no place in the preview for {needle:?}");
    let p = positions[0];
    from_click(world, doc, p.page, p.x + 1.0, p.y - 2.0).expect("a click on the text leads somewhere")
}

/// The jump must land in the right file, on the line that holds `needle`. It cannot be more
/// exact than that: Typst merges the plain text of a line into one element, so the preview
/// remembers where that run of text began, not each word in it.
fn assert_source(target: &JumpTarget, file: &str, source: &str, needle: &str) {
    let start = source.find(needle).unwrap();
    let line_start = source[..start].rfind('\n').map_or(0, |i| i + 1);
    let line_end = start + source[start..].find('\n').unwrap_or(source.len() - start);
    match target {
        JumpTarget::Source { file: f, package, offset } => {
            assert_eq!((f.as_str(), package.as_deref()), (file, None));
            assert!(
                (line_start..=line_end).contains(offset),
                "offset {offset} is not on the line of {needle:?} ({line_start}..{line_end})"
            );
        }
        other => panic!("expected a source position, got {other:?}"),
    }
}

// MARK: - Cursor to preview, and click back

#[test]
fn a_word_in_the_source_leads_to_the_preview_and_a_click_there_leads_back() {
    let project = TempDir::new();
    let source = format!("{PAGE}= Title\nHello brave new world\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    let target = round_trip(&world, &doc, "main.typ", &source, "brave");
    assert_source(&target, "main.typ", &source, "brave");
}

#[test]
fn different_lines_lead_back_to_their_own_line() {
    let project = TempDir::new();
    let source = format!("{PAGE}First paragraph is here\n\nSecond paragraph is there\n\nThird one is last\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    let mut offsets = Vec::new();
    for needle in ["First", "Second", "Third"] {
        let target = round_trip(&world, &doc, "main.typ", &source, needle);
        assert_source(&target, "main.typ", &source, needle);
        if let JumpTarget::Source { offset, .. } = target {
            offsets.push(offset);
        }
    }
    assert!(offsets[0] < offsets[1] && offsets[1] < offsets[2], "{offsets:?}");
}

#[test]
fn a_word_on_the_second_page_is_found_on_the_second_page() {
    let project = TempDir::new();
    let source = format!("{PAGE}First page\n#pagebreak()\nSecond page words\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    assert_eq!(doc.pages().len(), 2);
    let positions = from_cursor(&world, &doc, "main.typ", source.find("Second").unwrap());
    assert_eq!(positions[0].page, 2);
    let target = round_trip(&world, &doc, "main.typ", &source, "Second");
    assert_source(&target, "main.typ", &source, "Second");
}

#[test]
fn offsets_are_bytes_when_the_source_has_accents_and_emoji() {
    let project = TempDir::new();
    let source = format!("{PAGE}// è😀 commento\nÈ un caffè 😀 molto buono\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    let target = round_trip(&world, &doc, "main.typ", &source, "molto");
    assert_source(&target, "main.typ", &source, "molto");
    if let JumpTarget::Source { offset, .. } = target {
        assert!(source.is_char_boundary(offset), "{offset} is inside a character");
    }
}

#[test]
fn text_from_an_included_file_leads_to_that_file() {
    let project = TempDir::new();
    project.write("chapters/one.typ", "Chapter one has distinctive words.\n");
    let source = format!("{PAGE}Intro\n#include \"chapters/one.typ\"\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    let chapter = "Chapter one has distinctive words.\n";
    let target = round_trip(&world, &doc, "chapters/one.typ", chapter, "distinctive");
    assert_source(&target, "chapters/one.typ", chapter, "distinctive");
}

#[test]
fn the_source_that_counts_is_the_unsaved_text() {
    let project = TempDir::new();
    let on_disk = format!("{PAGE}Only the disk version\n");
    let world = world(&project, &on_disk);
    let edited = format!("{PAGE}A new first paragraph that moves things.\n\nOnly the edited version\n");
    world.set_overlay("main.typ", &edited).unwrap();
    let doc = compile(&world);
    let target = round_trip(&world, &doc, "main.typ", &edited, "edited version");
    assert_source(&target, "main.typ", &edited, "edited version");
}

#[test]
fn a_link_in_the_preview_leads_to_its_address() {
    let project = TempDir::new();
    let source = format!("{PAGE}Visit #link(\"https://example.com/page\")[the site] now\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    match round_trip(&world, &doc, "main.typ", &source, "the site") {
        JumpTarget::Url(url) => assert!(url.contains("example.com/page"), "{url}"),
        other => panic!("expected a link, got {other:?}"),
    }
}

// MARK: - Nowhere to go

#[test]
fn a_click_on_a_margin_or_off_the_page_leads_nowhere() {
    let project = TempDir::new();
    let source = format!("{PAGE}Some text\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    assert_eq!(from_click(&world, &doc, 1, 2.0, 2.0), None, "the corner of the margin");
    assert_eq!(from_click(&world, &doc, 1, 100_000.0, 100_000.0), None, "far outside the page");
    assert_eq!(from_click(&world, &doc, 1, -10.0, -10.0), None, "before the page");
}

#[test]
fn a_page_that_does_not_exist_or_a_coordinate_that_is_not_a_number_leads_nowhere() {
    let project = TempDir::new();
    let source = format!("{PAGE}Some text\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    assert_eq!(from_click(&world, &doc, 0, 30.0, 30.0), None, "pages start at 1");
    assert_eq!(from_click(&world, &doc, 2, 30.0, 30.0), None, "only one page");
    assert_eq!(from_click(&world, &doc, usize::MAX, 30.0, 30.0), None);
    for bad in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        assert_eq!(from_click(&world, &doc, 1, bad, 30.0), None);
        assert_eq!(from_click(&world, &doc, 1, 30.0, bad), None);
    }
}

#[test]
fn a_cursor_that_is_not_on_text_or_not_a_valid_place_gives_no_position() {
    let project = TempDir::new();
    let source = format!("{PAGE}// a comment\nWord é end\n");
    let world = world(&project, &source);
    let doc = compile(&world);
    let comment = source.find("// a comment").unwrap();
    assert!(from_cursor(&world, &doc, "main.typ", comment + 4).is_empty(), "inside a comment");

    let accent = source.find('é').unwrap();
    assert!(from_cursor(&world, &doc, "main.typ", accent + 1).is_empty(), "inside a two-byte character");
    assert!(from_cursor(&world, &doc, "main.typ", source.len() + 1).is_empty(), "past the end");
    assert!(from_cursor(&world, &doc, "main.typ", usize::MAX).is_empty());

    assert!(from_cursor(&world, &doc, "nowhere.typ", 0).is_empty(), "a file the project does not have");
    assert!(from_cursor(&world, &doc, "../outside.typ", 0).is_empty(), "not a project path");
}
