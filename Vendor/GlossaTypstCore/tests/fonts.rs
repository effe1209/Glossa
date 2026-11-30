//! The shared font set: what it holds, what order, and that it loads on demand.

use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

use glossa_typst_core::fonts::DirStats;
use glossa_typst_core::{Fonts, FontsBuilder, GlossaWorld};
use typst::foundations::Bytes;
use typst::text::Font;
use typst_layout::PagedDocument;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-fonts-test-{}-{}",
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

/// The raw files of the fonts built into the binary, with the extension their bytes call for.
fn embedded_files() -> Vec<(&'static [u8], &'static str)> {
    typst_assets::fonts()
        .map(|data| {
            let ext = match &data[..4] {
                b"OTTO" => "otf",
                b"ttcf" => "ttc",
                _ => "ttf",
            };
            (data, ext)
        })
        .collect()
}

fn faces_in(data: &[u8]) -> usize {
    Font::iter(Bytes::new(data.to_vec())).count()
}

fn families_of(data: &[u8]) -> Vec<String> {
    Font::iter(Bytes::new(data.to_vec())).map(|f| f.info().family.clone()).collect()
}

/// The embedded file holding `family`, and its extension.
fn file_for(family: &str) -> (&'static [u8], &'static str) {
    embedded_files()
        .into_iter()
        .find(|(data, _)| families_of(data).iter().any(|f| f == family))
        .unwrap_or_else(|| panic!("no embedded font file for {family}"))
}

fn write_font(dir: &Path, name: &str, family: &str) {
    let (data, ext) = file_for(family);
    fs::create_dir_all(dir).unwrap();
    fs::write(dir.join(format!("{name}.{ext}")), data).unwrap();
}

fn family_at(fonts: &Fonts, index: usize) -> String {
    fonts.book().info(index).unwrap().family.clone()
}

fn pdf_of(fonts: Arc<Fonts>, source: &str) -> Vec<u8> {
    let tmp = TempDir::new();
    let world = GlossaWorld::with_fonts(tmp.path(), "main.typ", fonts).unwrap();
    world.set_overlay("main.typ", source).unwrap();
    let doc = typst::compile::<PagedDocument>(&world).output.expect("compiles");
    typst_pdf::pdf(&doc, &typst_pdf::PdfOptions::default()).expect("exports")
}

fn contains(haystack: &[u8], needle: &str) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle.as_bytes())
}

// MARK: - Embedded fonts

#[test]
fn the_embedded_fonts_are_built_once_and_shared() {
    let a = Fonts::embedded();
    let b = Fonts::embedded();
    assert!(Arc::ptr_eq(&a, &b), "one font set per process");
    let expected: usize = embedded_files().iter().map(|(d, _)| faces_in(d)).sum();
    assert_eq!(a.len(), expected);
    assert!(!a.is_empty());
    assert!(a.report().is_empty());
    for family in ["Libertinus Serif", "New Computer Modern", "DejaVu Sans Mono"] {
        // The book keys families in lower case.
        assert!(a.book().contains_family(&family.to_lowercase()), "{family}");
    }
}

#[test]
fn many_worlds_use_the_same_font_set() {
    let fonts = Fonts::embedded();
    let tmp = TempDir::new();
    let one = GlossaWorld::with_fonts(tmp.path(), "main.typ", fonts.clone()).unwrap();
    let two = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    use typst::World;
    assert!(std::ptr::eq(one.book(), fonts.book()));
    assert!(std::ptr::eq(two.book(), fonts.book()), "`new` uses the shared embedded set");
}

// MARK: - An extra folder

#[test]
fn a_folder_adds_its_faces_and_comes_first_when_added_first() {
    let tmp = TempDir::new();
    write_font(tmp.path(), "a-mono", "DejaVu Sans Mono");
    let fonts = FontsBuilder::new().add_dir(tmp.path()).add_embedded().build();

    let (mono, _) = file_for("DejaVu Sans Mono");
    let embedded: usize = embedded_files().iter().map(|(d, _)| faces_in(d)).sum();
    assert_eq!(fonts.len(), faces_in(mono) + embedded);
    assert_eq!(family_at(&fonts, 0), "DejaVu Sans Mono", "added first, so first");
    assert_eq!(
        fonts.report().iter().map(|r| r.outcome.clone()).collect::<Vec<_>>(),
        vec![Ok(DirStats { faces: faces_in(mono), skipped: 0 })]
    );

    let after = FontsBuilder::new().add_embedded().add_dir(tmp.path()).build();
    assert_ne!(family_at(&after, 0), "DejaVu Sans Mono", "added last, so last");
}

#[test]
fn a_document_uses_a_font_found_in_the_folder() {
    let tmp = TempDir::new();
    write_font(tmp.path(), "serif", "Libertinus Serif");
    let only_serif = Arc::new(FontsBuilder::new().add_dir(tmp.path()).build());
    let pdf = pdf_of(only_serif, "#set text(font: \"Libertinus Serif\")\nHello");
    assert!(contains(&pdf, "Libertinus"), "the folder's font is embedded in the PDF");

    // The same document with only a mono font available falls back to it.
    let mono_dir = TempDir::new();
    write_font(mono_dir.path(), "mono", "DejaVu Sans Mono");
    let only_mono = Arc::new(FontsBuilder::new().add_dir(mono_dir.path()).build());
    let pdf = pdf_of(only_mono, "#set text(font: \"Libertinus Serif\")\nHello");
    assert!(!contains(&pdf, "Libertinus"));
    assert!(contains(&pdf, "DejaVu"));
}

#[test]
fn faces_are_read_when_asked_for_not_when_scanned() {
    let tmp = TempDir::new();
    write_font(tmp.path(), "mono", "DejaVu Sans Mono");
    let fonts = FontsBuilder::new().add_dir(tmp.path()).add_embedded().build();
    let scanned = faces_in(file_for("DejaVu Sans Mono").0);

    let first = fonts.font(0).expect("loaded on first use");
    assert_eq!(first.info().family, "DejaVu Sans Mono");

    // With the file gone, a face not yet used can no longer be read, but nothing else breaks.
    fs::remove_dir_all(tmp.path()).unwrap();
    if scanned > 1 {
        assert!(fonts.font(scanned - 1).is_none(), "its file is gone and it was never loaded");
    }
    assert!(fonts.font(0).is_some(), "an already loaded face stays");
    assert!(fonts.font(scanned).is_some(), "embedded faces never depend on the disk");
    assert!(fonts.font(fonts.len()).is_none(), "past the end");
}

// MARK: - What is skipped

#[test]
fn a_missing_folder_is_reported_and_does_not_stop_the_build() {
    let tmp = TempDir::new();
    let missing = tmp.path().join("no-such-folder");
    let fonts = FontsBuilder::new().add_dir(&missing).add_embedded().build();
    assert_eq!(fonts.len(), Fonts::embedded().len());
    let report = &fonts.report()[0];
    assert_eq!(report.path, missing);
    assert!(report.outcome.is_err());
}

#[test]
fn files_that_are_not_fonts_are_ignored_and_counted() {
    let tmp = TempDir::new();
    write_font(tmp.path(), "real", "DejaVu Sans Mono");
    fs::write(tmp.path().join("notes.txt"), "not a font").unwrap();
    fs::write(tmp.path().join("fake.ttf"), "not a font either").unwrap();
    fs::write(tmp.path().join("empty.otf"), "").unwrap();
    fs::write(tmp.path().join("._real.ttf"), "AppleDouble resource fork").unwrap();
    let fonts = FontsBuilder::new().add_dir(tmp.path()).build();
    let faces = faces_in(file_for("DejaVu Sans Mono").0);
    assert_eq!(fonts.report()[0].outcome, Ok(DirStats { faces, skipped: 2 }));
    assert_eq!(fonts.len(), faces);
}

#[test]
fn extensions_are_matched_without_regard_to_case() {
    let tmp = TempDir::new();
    let (data, ext) = file_for("DejaVu Sans Mono");
    fs::write(tmp.path().join(format!("LOUD.{}", ext.to_uppercase())), data).unwrap();
    assert_eq!(FontsBuilder::new().add_dir(tmp.path()).build().len(), faces_in(data));
}

// MARK: - Walking

#[test]
fn nested_folders_are_scanned_and_symlinked_folders_are_not_followed() {
    let tmp = TempDir::new();
    let root = tmp.path().join("fonts");
    write_font(&root.join("sub/deep"), "x", "DejaVu Sans Mono");
    let other = tmp.path().join("other");
    write_font(&other, "elsewhere", "Libertinus Serif");
    symlink(&root, root.join("sub/loop")).unwrap(); // a loop back to the top
    symlink(&other, root.join("link-to-other")).unwrap(); // a folder outside

    let fonts = FontsBuilder::new().add_dir(&root).build();
    assert_eq!(fonts.len(), faces_in(file_for("DejaVu Sans Mono").0), "only the real nested file");
    assert_eq!(family_at(&fonts, 0), "DejaVu Sans Mono");
}

#[test]
fn the_scan_stops_eight_folders_down() {
    let tmp = TempDir::new();
    let mut at_eight = tmp.path().to_path_buf();
    for level in 1..=8 {
        at_eight = at_eight.join(format!("l{level}"));
    }
    write_font(&at_eight, "x", "DejaVu Sans Mono");
    let found = FontsBuilder::new().add_dir(tmp.path()).build().len();
    assert_eq!(found, faces_in(file_for("DejaVu Sans Mono").0), "eight levels down is found");

    let too_deep = TempDir::new();
    let mut at_nine = too_deep.path().to_path_buf();
    for level in 1..=9 {
        at_nine = at_nine.join(format!("l{level}"));
    }
    write_font(&at_nine, "x", "DejaVu Sans Mono");
    assert_eq!(FontsBuilder::new().add_dir(too_deep.path()).build().len(), 0, "nine is not");
}

#[test]
fn the_order_is_the_same_on_every_run_and_a_folder_added_twice_counts_once() {
    let tmp = TempDir::new();
    write_font(tmp.path(), "b-serif", "Libertinus Serif");
    write_font(tmp.path(), "a-mono", "DejaVu Sans Mono");
    let alias = tmp.path().parent().unwrap().join(format!("alias-{}", std::process::id()));
    symlink(tmp.path(), &alias).unwrap();

    let build = || FontsBuilder::new().add_dir(tmp.path()).add_dir(&alias).build();
    let (one, two) = (build(), build());
    assert_eq!(one.len(), two.len());
    for i in 0..one.len() {
        assert_eq!(family_at(&one, i), family_at(&two, i), "face {i}");
    }
    assert_eq!(family_at(&one, 0), "DejaVu Sans Mono", "a-mono sorts before b-serif");
    let once = faces_in(file_for("DejaVu Sans Mono").0) + faces_in(file_for("Libertinus Serif").0);
    assert_eq!(one.len(), once, "the alias is the same folder");
    assert_eq!(one.report().len(), 1);
    fs::remove_file(alias).unwrap();
}
