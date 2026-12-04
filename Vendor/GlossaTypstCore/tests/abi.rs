//! The C ABI used the way Swift will use it: through the `gt_*` functions only, with their
//! pointers, lengths and buffers, and everything freed.

use std::ffi::CStr;
use std::fs;
use std::path::{Path, PathBuf};
use std::ptr;
use std::slice;
use std::sync::atomic::{AtomicU32, Ordering};

use glossa_typst_core::ffi::*;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-abi-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&path).unwrap();
        TempDir(path.canonicalize().unwrap())
    }
    fn path(&self) -> &Path {
        &self.0
    }
    fn write(&self, rel: &str, contents: impl AsRef<[u8]>) {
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

fn bytes(buffer: &GtBuffer) -> Vec<u8> {
    if buffer.ptr.is_null() {
        return Vec::new();
    }
    unsafe { slice::from_raw_parts(buffer.ptr, buffer.len) }.to_vec()
}

fn text(buffer: &GtBuffer) -> String {
    String::from_utf8(bytes(buffer)).expect("UTF-8")
}

/// Takes a result apart (and frees it): (status, data, error).
fn open(result: GtResult) -> (i32, String, String) {
    let parts = (result.status, text(&result.data), text(&result.error));
    unsafe { gt_result_free(result) };
    parts
}

fn ok(result: GtResult) -> String {
    let (status, data, error) = open(result);
    assert_eq!(status, GT_OK, "error: {error}");
    data
}

fn status(result: GtResult) -> (i32, String) {
    let (status, _, error) = open(result);
    (status, error)
}

struct Compiled {
    status: i32,
    generation: u64,
    pages: u32,
    pdf: Vec<u8>,
    diagnostics: String,
    error: String,
}

fn compile(world: *const GtWorld, generation: u64) -> Compiled {
    let out = unsafe { gt_world_compile(world, generation) };
    let compiled = Compiled {
        status: out.status,
        generation: out.generation,
        pages: out.pages,
        pdf: bytes(&out.pdf),
        diagnostics: text(&out.diagnostics),
        error: text(&out.error),
    };
    unsafe { gt_compile_output_free(out) };
    compiled
}

/// An engine and one world over `project`, freed when dropped.
struct Fixture {
    engine: *mut GtEngine,
    world: *mut GtWorld,
}

impl Fixture {
    fn new(project: &TempDir) -> Self {
        let engine = gt_engine_new();
        assert!(!engine.is_null());
        Self::with_engine(engine, project)
    }

    fn with_engine(engine: *mut GtEngine, project: &TempDir) -> Self {
        let root = project.path().to_str().unwrap();
        let mut world = ptr::null_mut();
        let result = unsafe { gt_world_new(engine, root.as_ptr(), root.len(), b"main.typ".as_ptr(), 8, &mut world) };
        ok(result);
        assert!(!world.is_null());
        Fixture { engine, world }
    }

    fn overlay(&self, path: &str, text: &str) {
        ok(unsafe { gt_world_set_overlay(self.world, path.as_ptr(), path.len(), text.as_ptr(), text.len()) });
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        unsafe {
            gt_world_free(self.world);
            gt_engine_free(self.engine);
        }
    }
}

const PAGE: &str = "#set page(width: 10cm, height: 6cm, margin: 1cm)\n";

// MARK: - Versions

#[test]
fn the_abi_and_typst_versions_are_reported() {
    assert_eq!(gt_abi_version(), GT_ABI_VERSION);
    assert_eq!(GT_ABI_VERSION, 1);
    let version = unsafe { CStr::from_ptr(gt_typst_version()) }.to_str().unwrap();
    assert_eq!(version, "0.15.1");
}

// MARK: - Compiling

#[test]
fn a_document_compiles_to_a_pdf_with_its_generation_echoed() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", &format!("{PAGE}= Hello\nFrom memory.\n"));
    let c = compile(fixture.world, 7);
    assert_eq!((c.status, c.generation, c.pages), (GT_OK, 7, 1));
    assert!(c.pdf.starts_with(b"%PDF-"));
    assert_eq!(c.diagnostics, r#"{"version":1,"diagnostics":[]}"#);
    assert!(c.error.is_empty());
    assert!(!project.path().join("main.typ").exists(), "nothing was written next to the project");
}

#[test]
fn a_document_with_errors_gives_diagnostics_and_no_pdf() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", "= Title\n#let x = (1, 2\n");
    let c = compile(fixture.world, 1);
    assert_eq!((c.status, c.pages), (GT_ERR_COMPILE, 0));
    assert!(c.pdf.is_empty());
    assert!(c.diagnostics.contains("\"severity\":\"error\"") && c.diagnostics.contains("unclosed delimiter"), "{}", c.diagnostics);
    assert!(c.error.is_empty(), "a document error is a status, not an `error` message");
}

#[test]
fn warnings_come_with_a_good_pdf() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", "#set text(font: \"NoSuchFontAnywhere\")\nFine.\n");
    let c = compile(fixture.world, 1);
    assert_eq!(c.status, GT_OK);
    assert!(c.pdf.starts_with(b"%PDF-"));
    assert!(c.diagnostics.contains("\"severity\":\"warning\""), "{}", c.diagnostics);
}

#[test]
fn overlay_removal_invalidation_and_the_main_file_change_what_compiles() {
    let project = TempDir::new();
    project.write("main.typ", &format!("{PAGE}On disk, one page."));
    project.write("other.typ", &format!("{PAGE}Other\n#pagebreak()\nTwo pages."));
    let fixture = Fixture::new(&project);
    assert_eq!(compile(fixture.world, 1).pages, 1);

    fixture.overlay("main.typ", &format!("{PAGE}Edited\n#pagebreak()\nTwo pages now."));
    assert_eq!(compile(fixture.world, 2).pages, 2);
    ok(unsafe { gt_world_remove_overlay(fixture.world, b"main.typ".as_ptr(), 8) });
    assert_eq!(compile(fixture.world, 3).pages, 1, "back to the disk");

    project.write("main.typ", &format!("{PAGE}Changed on disk\n#pagebreak()\n#pagebreak()\nThree."));
    assert_eq!(compile(fixture.world, 4).pages, 1, "cached until told");
    ok(unsafe { gt_world_invalidate(fixture.world, b"main.typ".as_ptr(), 8) });
    assert_eq!(compile(fixture.world, 5).pages, 3);

    ok(unsafe { gt_world_set_main(fixture.world, b"other.typ".as_ptr(), 9) });
    assert_eq!(compile(fixture.world, 6).pages, 2);
}

#[test]
fn an_empty_text_may_come_with_a_null_pointer() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    ok(unsafe { gt_world_set_overlay(fixture.world, b"main.typ".as_ptr(), 8, ptr::null(), 0) });
    assert_eq!(compile(fixture.world, 1).status, GT_OK);
}

// MARK: - Fonts and packages

#[test]
fn font_folders_count_until_the_first_world_freezes_them() {
    let fonts = TempDir::new();
    let (data, ext) = {
        let data = typst_assets::fonts().next().unwrap();
        (data, if &data[..4] == b"OTTO" { "otf" } else { "ttf" })
    };
    fonts.write(&format!("copy.{ext}"), data);
    let faces = typst::text::Font::iter(typst::foundations::Bytes::new(data.to_vec())).count() as i64;

    let plain = gt_engine_new();
    let baseline = unsafe { gt_engine_font_count(plain) };
    unsafe { gt_engine_free(plain) };

    let engine = gt_engine_new();
    let dir = fonts.path().to_str().unwrap();
    ok(unsafe { gt_engine_add_font_dir(engine, dir.as_ptr(), dir.len()) });
    let missing = "/no/such/font/folder";
    ok(unsafe { gt_engine_add_font_dir(engine, missing.as_ptr(), missing.len()) }); // skipped, not fatal
    assert_eq!(unsafe { gt_engine_font_count(engine) }, baseline + faces);

    // Counting froze the set.
    let (code, message) = status(unsafe { gt_engine_add_font_dir(engine, dir.as_ptr(), dir.len()) });
    assert_eq!(code, GT_ERR_STATE, "{message}");
    unsafe { gt_engine_free(engine) };
}

#[test]
fn packages_come_from_the_folders_the_engine_was_given() {
    let project = TempDir::new();
    let cache = TempDir::new();
    let local = TempDir::new();
    for (root, namespace, name) in [(cache.path(), "preview", "demo"), (local.path(), "local", "mine")] {
        let dir = root.join(namespace).join(name).join("1.0.0");
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("typst.toml"), format!("[package]\nname = \"{name}\"\nversion = \"1.0.0\"\nentrypoint = \"lib.typ\"\n")).unwrap();
        fs::write(dir.join("lib.typ"), "#let greet() = [Hello]").unwrap();
    }
    let engine = gt_engine_new();
    let (c, l) = (cache.path().to_str().unwrap(), local.path().to_str().unwrap());
    ok(unsafe { gt_engine_set_packages(engine, c.as_ptr(), c.len(), l.as_ptr(), l.len(), false) });
    let fixture = Fixture::with_engine(engine, &project);
    fixture.overlay("main.typ", "#import \"@preview/demo:1.0.0\": greet\n#import \"@local/mine:1.0.0\": greet as mine\n#greet() #mine()");
    assert_eq!(compile(fixture.world, 1).status, GT_OK);

    fixture.overlay("main.typ", "#import \"@preview/absent:1.0.0\": greet");
    let c = compile(fixture.world, 2);
    assert_eq!(c.status, GT_ERR_COMPILE);
    assert!(c.diagnostics.contains("offline mode"), "network is off: {}", c.diagnostics);
}

#[test]
fn without_packages_configured_none_are_found() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", "#import \"@preview/demo:1.0.0\": greet");
    let c = compile(fixture.world, 1);
    assert_eq!(c.status, GT_ERR_COMPILE);
    assert!(c.diagnostics.contains("package not found"), "{}", c.diagnostics);
}

// MARK: - Completing

#[test]
fn completions_come_from_the_unsaved_text() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    let source = "#let mycolor = red\n#set text(fill: myc";
    fixture.overlay("main.typ", source);
    let reply = ok(unsafe { gt_world_complete(fixture.world, b"main.typ".as_ptr(), 8, source.len(), 0) });
    assert!(reply.starts_with(r#"{"version":1,"completions":{"from":"#), "{reply}");
    assert!(reply.contains(r#""label":"mycolor""#), "{reply}");
    let nothing = ok(unsafe { gt_world_complete(fixture.world, b"main.typ".as_ptr(), 8, 10_000, 0) });
    assert_eq!(nothing, r#"{"version":1,"completions":null}"#);
    let null_world = unsafe { gt_world_complete(std::ptr::null(), b"main.typ".as_ptr(), 8, 0, 0) };
    assert_eq!(null_world.status, GT_ERR_INVALID_ARG);
    unsafe { gt_result_free(null_world) };
}

// MARK: - Jumping

#[test]
fn jumps_use_the_last_good_preview_even_while_the_source_has_errors() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    let source = format!("{PAGE}Some text to point at\n");
    fixture.overlay("main.typ", &source);

    // Nothing compiled yet: nowhere to go.
    assert_eq!(ok(unsafe { gt_world_jump_from_cursor(fixture.world, b"main.typ".as_ptr(), 8, 60) }), r#"{"version":1,"positions":[]}"#);
    assert_eq!(ok(unsafe { gt_world_jump_from_click(fixture.world, 1, 50.0, 50.0) }), r#"{"version":1,"target":null}"#);

    assert_eq!(compile(fixture.world, 1).status, GT_OK);
    let offset = source.find("Some text").unwrap();
    let positions = ok(unsafe { gt_world_jump_from_cursor(fixture.world, b"main.typ".as_ptr(), 8, offset) });
    assert!(positions.contains("\"page\":1"), "{positions}");

    // Break the source after the text: the compilation fails, but the last good preview is
    // kept, and the text before the edit still leads to the same place in it.
    fixture.overlay("main.typ", &format!("{source}#let x = (1,\n"));
    assert_eq!(compile(fixture.world, 2).status, GT_ERR_COMPILE);
    let again = ok(unsafe { gt_world_jump_from_cursor(fixture.world, b"main.typ".as_ptr(), 8, offset) });
    assert_eq!(again, positions);
}

#[test]
fn a_click_leads_back_to_the_source() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    let source = format!("{PAGE}Some text to point at\n");
    fixture.overlay("main.typ", &source);
    compile(fixture.world, 1);
    let offset = source.find("Some text").unwrap();
    let positions = ok(unsafe { gt_world_jump_from_cursor(fixture.world, b"main.typ".as_ptr(), 8, offset) });
    // {"version":1,"positions":[{"page":1,"x":..,"y":..}]}: read the first x and y.
    let number = |key: &str| -> f64 {
        let at = positions.find(&format!("\"{key}\":")).unwrap() + key.len() + 3;
        positions[at..].split(|c| c == ',' || c == '}').next().unwrap().parse().unwrap()
    };
    let (x, y) = (number("x"), number("y"));
    let target = ok(unsafe { gt_world_jump_from_click(fixture.world, 1, x + 1.0, y - 2.0) });
    assert!(target.contains("\"kind\":\"source\"") && target.contains("\"file\":\"main.typ\""), "{target}");
}

// MARK: - Highlighting

#[test]
fn highlighting_needs_no_engine_and_can_be_limited_to_a_range() {
    let code = "#let a = 1 // c";
    let all = ok(unsafe { gt_highlight(code.as_ptr(), code.len()) });
    assert!(all.starts_with(r#"{"version":1,"spans":["#) && all.contains("\"tag\":\"keyword\"") && all.contains("\"tag\":\"comment\""), "{all}");
    let part = ok(unsafe { gt_highlight_range(code.as_ptr(), code.len(), 0, 4) });
    assert_eq!(part, r#"{"version":1,"spans":[{"start":0,"end":4,"tag":"keyword"}]}"#);
    assert_eq!(ok(unsafe { gt_highlight(ptr::null(), 0) }), r#"{"version":1,"spans":[]}"#);
}

// MARK: - Bad arguments

#[test]
fn bad_arguments_are_refused_with_a_status_and_never_crash() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    let (world, engine) = (fixture.world, fixture.engine);
    let invalid_utf8 = [0xff_u8, 0xfe, 0x00];
    let root = project.path().to_str().unwrap();
    let mut out: *mut GtWorld = ptr::null_mut();
    unsafe {
        // Null handles.
        assert_eq!(status(gt_engine_add_font_dir(ptr::null(), b"x".as_ptr(), 1)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_engine_set_packages(ptr::null(), b"x".as_ptr(), 1, ptr::null(), 0, false)).0, GT_ERR_INVALID_ARG);
        assert_eq!(gt_engine_font_count(ptr::null()), -1);
        assert_eq!(status(gt_world_new(ptr::null(), root.as_ptr(), root.len(), b"main.typ".as_ptr(), 8, &mut out)).0, GT_ERR_INVALID_ARG);
        assert!(out.is_null());
        assert_eq!(status(gt_world_set_main(ptr::null(), b"a".as_ptr(), 1)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_world_jump_from_click(ptr::null(), 1, 0.0, 0.0)).0, GT_ERR_INVALID_ARG);
        let c = gt_world_compile(ptr::null(), 9);
        assert_eq!((c.status, c.generation), (GT_ERR_INVALID_ARG, 9));
        gt_compile_output_free(c);
        gt_world_free(ptr::null_mut());
        gt_engine_free(ptr::null_mut());

        // A null pointer with a length, and text that is not UTF-8.
        assert_eq!(status(gt_world_set_overlay(world, ptr::null(), 4, b"x".as_ptr(), 1)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_world_set_overlay(world, b"main.typ".as_ptr(), 8, ptr::null(), 4)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_world_set_overlay(world, invalid_utf8.as_ptr(), 3, b"x".as_ptr(), 1)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_world_set_overlay(world, b"main.typ".as_ptr(), 8, invalid_utf8.as_ptr(), 3)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_highlight(invalid_utf8.as_ptr(), 3)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_world_jump_from_cursor(world, invalid_utf8.as_ptr(), 3, 0)).0, GT_ERR_INVALID_ARG);

        // Paths that are not project paths, and empty required strings.
        for bad in ["../outside.typ", "a/../../b.typ", "dir\\file.typ"] {
            assert_eq!(status(gt_world_set_overlay(world, bad.as_ptr(), bad.len(), b"x".as_ptr(), 1)).0, GT_ERR_INVALID_ARG, "{bad}");
            assert_eq!(status(gt_world_set_main(world, bad.as_ptr(), bad.len())).0, GT_ERR_INVALID_ARG, "{bad}");
        }
        assert_eq!(status(gt_world_new(engine, root.as_ptr(), 0, b"main.typ".as_ptr(), 8, &mut out)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_world_new(engine, root.as_ptr(), root.len(), ptr::null(), 0, &mut out)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_engine_add_font_dir(engine, b"".as_ptr(), 0)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_engine_set_packages(engine, b"".as_ptr(), 0, ptr::null(), 0, false)).0, GT_ERR_INVALID_ARG);
        assert_eq!(status(gt_world_new(engine, root.as_ptr(), root.len(), b"main.typ".as_ptr(), 8, ptr::null_mut())).0, GT_ERR_INVALID_ARG);

        // A folder that is not there is an I/O error, with a message.
        let missing = "/no/such/project/folder";
        let (code, message) = status(gt_world_new(engine, missing.as_ptr(), missing.len(), b"main.typ".as_ptr(), 8, &mut out));
        assert_eq!(code, GT_ERR_IO);
        assert!(message.contains(missing) && out.is_null(), "{message}");
    }
    // The world that was already open is unharmed by all of the above.
    fixture.overlay("main.typ", "= Still fine");
    assert_eq!(compile(world, 1).status, GT_OK);
}

// MARK: - The header and the code agree

#[test]
fn the_checked_in_header_matches_the_exported_functions_and_constants() {
    let source = include_str!("../src/ffi.rs");
    let header = include_str!("../include/glossa_typst_core.h");

    // Every exported function is declared, and nothing else is.
    let exported: Vec<&str> = source
        .lines()
        .filter_map(|line| {
            let line = line.trim_start();
            let rest = line.strip_prefix("pub unsafe extern \"C\" fn ").or_else(|| line.strip_prefix("pub extern \"C\" fn "))?;
            rest.split('(').next()
        })
        .collect();
    assert!(exported.len() >= 20, "found only {exported:?}");
    for name in &exported {
        assert!(header.contains(&format!(" {name}(")) || header.contains(&format!("*{name}(")), "{name} is not in the header");
    }
    // ...and the header declares nothing that is not exported. Declarations are the lines
    // outside comments that have `gt_name(`; the signature may continue on the next lines.
    let declared: std::collections::BTreeSet<&str> = header
        .lines()
        .map(str::trim_start)
        .filter(|l| !l.starts_with('*') && !l.starts_with("/*") && !l.starts_with("//"))
        .filter_map(|l| {
            let start = l.find("gt_")?;
            let name: &str = l[start..].split(|c: char| !(c.is_ascii_alphanumeric() || c == '_')).next()?;
            l[start + name.len()..].starts_with('(').then_some(name)
        })
        .collect();
    let exported_set: std::collections::BTreeSet<&str> = exported.iter().copied().collect();
    assert_eq!(declared, exported_set, "the header and src/ffi.rs disagree");

    // The constants have the values the code has.
    for (name, value) in [
        ("GT_ABI_VERSION", GT_ABI_VERSION as i32),
        ("GT_OK", GT_OK),
        ("GT_ERR_COMPILE", GT_ERR_COMPILE),
        ("GT_ERR_INVALID_ARG", GT_ERR_INVALID_ARG),
        ("GT_ERR_PANIC", GT_ERR_PANIC),
        ("GT_ERR_STATE", GT_ERR_STATE),
        ("GT_ERR_IO", GT_ERR_IO),
        ("GT_PDF_STANDARD_DEFAULT", GT_PDF_STANDARD_DEFAULT as i32),
        ("GT_PDF_STANDARD_A_2B", GT_PDF_STANDARD_A_2B as i32),
        ("GT_PDF_STANDARD_A_3B", GT_PDF_STANDARD_A_3B as i32),
        ("GT_PDF_STANDARD_A_4", GT_PDF_STANDARD_A_4 as i32),
    ] {
        assert!(header.contains(&format!("#define {name} {value}\n")), "{name} should be {value} in the header");
    }
    assert!(!header.contains("JSON_VERSION"), "an internal constant leaked into the header");
}

// MARK: - Exporting

fn export(world: *const GtWorld, generation: u64, standard: u32) -> Compiled {
    let out = unsafe { gt_world_export_pdf(world, generation, standard) };
    let exported = Compiled {
        status: out.status,
        generation: out.generation,
        pages: out.pages,
        pdf: bytes(&out.pdf),
        diagnostics: text(&out.diagnostics),
        error: text(&out.error),
    };
    unsafe { gt_compile_output_free(out) };
    exported
}

fn contains(haystack: &[u8], needle: &str) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle.as_bytes())
}

#[test]
fn an_export_makes_the_pdf_of_the_current_text_not_the_files() {
    let project = TempDir::new();
    project.write("main.typ", format!("{PAGE}On disk\n"));
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", &format!("{PAGE}Unsaved\n#pagebreak()\nSecond page\n"));
    let out = export(fixture.world, 7, GT_PDF_STANDARD_DEFAULT);
    assert_eq!(out.status, GT_OK, "{}", out.error);
    assert_eq!(out.generation, 7);
    assert_eq!(out.pages, 2, "the unsaved text, which has two pages, not the file's one");
    assert!(out.pdf.starts_with(b"%PDF-"));
    assert!(!contains(&out.pdf, "pdfaid"), "the default is not an archival PDF");
}

#[test]
fn an_archival_standard_is_written_into_the_pdf() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", &format!("{PAGE}= Archive me\nSome text.\n"));
    for (standard, part) in [(GT_PDF_STANDARD_A_2B, "2"), (GT_PDF_STANDARD_A_3B, "3"), (GT_PDF_STANDARD_A_4, "4")] {
        let out = export(fixture.world, 1, standard);
        assert_eq!(out.status, GT_OK, "standard {standard}: {} {}", out.error, out.diagnostics);
        assert!(out.pdf.starts_with(b"%PDF-"));
        assert!(contains(&out.pdf, "pdfaid:part"), "standard {standard} has PDF/A metadata");
        assert!(contains(&out.pdf, &format!("<pdfaid:part>{part}</pdfaid:part>")), "standard {standard} is part {part}");
    }
}

#[test]
fn an_unknown_standard_is_an_invalid_argument_and_makes_no_file() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", &format!("{PAGE}Hello\n"));
    let out = export(fixture.world, 3, 99);
    assert_eq!(out.status, GT_ERR_INVALID_ARG);
    assert!(out.pdf.is_empty());
    assert!(out.error.contains("99"), "{}", out.error);
    assert_eq!(out.generation, 3);
}

#[test]
fn a_document_with_errors_exports_no_pdf_and_says_why() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", &format!("{PAGE}#let x = (1,\n"));
    for standard in [GT_PDF_STANDARD_DEFAULT, GT_PDF_STANDARD_A_2B] {
        let out = export(fixture.world, 2, standard);
        assert_eq!(out.status, GT_ERR_COMPILE);
        assert!(out.pdf.is_empty(), "no PDF from a document with errors");
        assert!(out.diagnostics.contains("\"error\""), "{}", out.diagnostics);
    }
}

#[test]
fn exporting_without_a_world_is_an_invalid_argument() {
    let out = unsafe { gt_world_export_pdf(ptr::null(), 5, GT_PDF_STANDARD_DEFAULT) };
    assert_eq!(out.status, GT_ERR_INVALID_ARG);
    assert_eq!(out.generation, 5);
    unsafe { gt_compile_output_free(out) };
}

#[test]
fn the_default_export_and_a_compilation_make_the_same_pdf() {
    let project = TempDir::new();
    let fixture = Fixture::new(&project);
    fixture.overlay("main.typ", &format!("{PAGE}Same\n"));
    let compiled = compile(fixture.world, 1);
    let exported = export(fixture.world, 2, GT_PDF_STANDARD_DEFAULT);
    assert_eq!((compiled.status, exported.status), (GT_OK, GT_OK));
    assert_eq!(compiled.pages, exported.pages);
    assert!(exported.pdf.starts_with(b"%PDF-"));
}
