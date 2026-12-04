//! The C ABI: everything Swift calls.
//!
//! The rules, which every function below follows:
//! - **No panic crosses the boundary.** Each function runs inside [`guard`], which turns a
//!   panic into a `GT_ERR_PANIC` status (or, for functions that return no status, into the
//!   neutral value). An abort, for instance running out of memory, is still fatal.
//! - **Rust owns what it returns.** Text and bytes come back in a [`GtBuffer`], released with
//!   `gt_buffer_free` (or with the `*_free` of the struct that holds it). Never with `free`.
//! - **Structured data is JSON**, not C structs, so the interface does not break when a
//!   field is added. Positions in it are byte offsets (see `diagnostics`).
//! - **Strings are UTF-8 pointer plus length**, never NUL-terminated. A zero length may come
//!   with a null pointer.
//! - **Handles are opaque.** A handle must be passed back unchanged and freed exactly once.
//!   A null handle is rejected with `GT_ERR_INVALID_ARG`; a dangling one cannot be detected.
//! - **Threads.** Any function may be called from any thread. Calls on one world are
//!   serialized inside; compilations of different worlds run in parallel.
//!
//! `gt_abi_version` and `gt_typst_version` return constants and so cannot panic.

use std::any::Any;
use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;
use std::ptr;
use std::slice;
use std::sync::{Arc, Mutex, RwLock};
use std::time::Instant;

use typst_layout::PagedDocument;

use crate::diagnostics::{collect, to_json as diagnostics_json};
use crate::fonts::{Fonts, FontsBuilder};
use crate::autocomplete::{complete, to_json as completions_json};
use crate::highlight::{highlight, highlight_range, to_json as highlight_json};
use crate::jump::{from_click, from_cursor, positions_to_json, target_to_json};
use crate::packages::{Packages, PackagesConfig};
use crate::world::{GlossaWorld, WorldError};

/// Bumped when a function or struct changes in a way an older caller would misread.
pub const GT_ABI_VERSION: u32 = 1;

/// Success.
pub const GT_OK: i32 = 0;
/// The document has errors; the diagnostics say which.
pub const GT_ERR_COMPILE: i32 = 1;
/// An argument was null, not valid UTF-8, or not a valid project path.
pub const GT_ERR_INVALID_ARG: i32 = 2;
/// A Rust panic was caught at the boundary.
pub const GT_ERR_PANIC: i32 = 3;
/// The call is not allowed now (fonts can no longer be added once a world exists).
pub const GT_ERR_STATE: i32 = 4;
/// A folder could not be opened.
pub const GT_ERR_IO: i32 = 5;

/// The PDF the export makes: plain PDF (what the preview shows) ...
pub const GT_PDF_STANDARD_DEFAULT: u32 = 0;
/// ... or one that conforms to an archival standard, which Typst checks while it writes it.
pub const GT_PDF_STANDARD_A_2B: u32 = 1;
pub const GT_PDF_STANDARD_A_3B: u32 = 2;
pub const GT_PDF_STANDARD_A_4: u32 = 3;

/// Bytes owned by Rust. Empty is a null pointer with length 0.
#[repr(C)]
pub struct GtBuffer {
    pub ptr: *mut u8,
    pub len: usize,
}

impl GtBuffer {
    const EMPTY: GtBuffer = GtBuffer { ptr: ptr::null_mut(), len: 0 };

    fn from_bytes(bytes: Vec<u8>) -> Self {
        if bytes.is_empty() {
            return GtBuffer::EMPTY;
        }
        let boxed = bytes.into_boxed_slice();
        let len = boxed.len();
        GtBuffer { ptr: Box::into_raw(boxed) as *mut u8, len }
    }

    fn from_text(text: impl Into<String>) -> Self {
        Self::from_bytes(text.into().into_bytes())
    }

    /// # Safety
    /// `self` must come from `from_bytes` and not have been freed.
    unsafe fn release(&mut self) {
        if !self.ptr.is_null() {
            drop(Box::from_raw(ptr::slice_from_raw_parts_mut(self.ptr, self.len)));
        }
        *self = GtBuffer::EMPTY;
    }
}

/// The outcome of a call that returns text. On `GT_OK`, `data` holds the JSON (if the call
/// returns any); otherwise `error` holds a UTF-8 message.
#[repr(C)]
pub struct GtResult {
    pub status: i32,
    pub data: GtBuffer,
    pub error: GtBuffer,
}

impl GtResult {
    fn ok() -> Self {
        GtResult { status: GT_OK, data: GtBuffer::EMPTY, error: GtBuffer::EMPTY }
    }

    fn json(data: String) -> Self {
        GtResult { status: GT_OK, data: GtBuffer::from_text(data), error: GtBuffer::EMPTY }
    }

    fn err(status: i32, message: impl Into<String>) -> Self {
        GtResult { status, data: GtBuffer::EMPTY, error: GtBuffer::from_text(message) }
    }
}

/// The outcome of a compilation.
///
/// `status` is `GT_OK` (a PDF was made, possibly with warnings), `GT_ERR_COMPILE` (the
/// document has errors: no PDF, the diagnostics say which) or another `GT_ERR_*` (the call
/// itself failed: see `error`). `generation` is the number the caller passed, so a result that
/// arrives late can be recognized as stale.
#[repr(C)]
pub struct GtCompileOutput {
    pub status: i32,
    pub generation: u64,
    /// Pages of the document, 0 unless `status` is `GT_OK`.
    pub pages: u32,
    /// How long compiling and exporting took, in microseconds.
    pub duration_micros: u64,
    /// The PDF.
    pub pdf: GtBuffer,
    /// The diagnostics as JSON (`diagnostics.rs`), for `GT_OK` and `GT_ERR_COMPILE`.
    pub diagnostics: GtBuffer,
    pub error: GtBuffer,
}

impl GtCompileOutput {
    fn failure(generation: u64, status: i32, message: impl Into<String>) -> Self {
        GtCompileOutput {
            status,
            generation,
            pages: 0,
            duration_micros: 0,
            pdf: GtBuffer::EMPTY,
            diagnostics: GtBuffer::EMPTY,
            error: GtBuffer::from_text(message),
        }
    }
}

/// Settings and shared state for every world: the fonts, built once, and the packages.
pub struct GtEngine {
    state: Mutex<EngineState>,
}

#[derive(Default)]
struct EngineState {
    /// Folders collected until the first world is made.
    builder: Option<FontsBuilder>,
    /// The frozen set, once a world needs it.
    fonts: Option<Arc<Fonts>>,
    packages: Option<Arc<Packages>>,
}

/// A project being compiled, with its unsaved text and the last good preview.
pub struct GtWorld {
    world: RwLock<GlossaWorld>,
    /// The last document that compiled, kept so a click in the preview can still be resolved
    /// while the source has errors.
    last_document: Mutex<Option<PagedDocument>>,
}

// MARK: - Guarding

fn panic_message(payload: &(dyn Any + Send)) -> String {
    payload
        .downcast_ref::<&str>()
        .map(|s| (*s).to_string())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "unknown panic".to_string())
}

/// Runs `body`, turning a panic into `on_panic(message)`. Every exported function that can
/// panic goes through this.
fn guard<R>(name: &'static str, body: impl FnOnce() -> R, on_panic: impl FnOnce(String) -> R) -> R {
    match catch_unwind(AssertUnwindSafe(|| {
        #[cfg(test)]
        test_hooks::fire(name);
        body()
    })) {
        Ok(value) => value,
        Err(payload) => on_panic(format!("internal panic in {name}: {}", panic_message(&*payload))),
    }
}

fn guard_result(name: &'static str, body: impl FnOnce() -> GtResult) -> GtResult {
    guard(name, body, |message| GtResult::err(GT_ERR_PANIC, message))
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// # Safety
/// `ptr` must point to `len` readable bytes, unless `len` is 0.
unsafe fn text_arg<'a>(ptr: *const u8, len: usize, what: &str) -> Result<&'a str, String> {
    if len == 0 {
        return Ok("");
    }
    if ptr.is_null() {
        return Err(format!("{what}: null pointer"));
    }
    std::str::from_utf8(slice::from_raw_parts(ptr, len)).map_err(|_| format!("{what} is not valid UTF-8"))
}

fn world_error(error: WorldError) -> GtResult {
    match error {
        WorldError::Root { .. } => GtResult::err(GT_ERR_IO, error.to_string()),
        WorldError::InvalidPath { .. } => GtResult::err(GT_ERR_INVALID_ARG, error.to_string()),
    }
}

// MARK: - Versions

/// The ABI version this library was built with: compare it with the header's
/// `GT_ABI_VERSION` at start-up.
#[no_mangle]
pub extern "C" fn gt_abi_version() -> u32 {
    GT_ABI_VERSION
}

/// The Typst version compiled in, as a static NUL-terminated string.
#[no_mangle]
pub extern "C" fn gt_typst_version() -> *const c_char {
    c"0.15.1".as_ptr()
}

// MARK: - Engine

/// A new engine with the embedded fonts and no packages. Null only if creating it panicked.
/// Free it with `gt_engine_free`, after every world made from it.
#[no_mangle]
pub extern "C" fn gt_engine_new() -> *mut GtEngine {
    guard(
        "gt_engine_new",
        || {
            let state = EngineState { builder: Some(FontsBuilder::new()), ..EngineState::default() };
            Box::into_raw(Box::new(GtEngine { state: Mutex::new(state) }))
        },
        |_| ptr::null_mut(),
    )
}

/// # Safety
/// `engine` must come from `gt_engine_new`, be freed once, and not be used afterwards.
#[no_mangle]
pub unsafe extern "C" fn gt_engine_free(engine: *mut GtEngine) {
    guard(
        "gt_engine_free",
        || {
            if !engine.is_null() {
                drop(Box::from_raw(engine));
            }
        },
        |_| (),
    )
}

/// Adds the fonts under a folder. Folders added first win over later ones, and the embedded
/// fonts come last. Scanning reads every font file once, so call it off the main thread.
/// A folder that cannot be read is skipped without failing the call. Not allowed once a
/// world has been made (`GT_ERR_STATE`).
///
/// # Safety
/// `path` must point to `len` readable bytes; `engine` must be a live engine.
#[no_mangle]
pub unsafe extern "C" fn gt_engine_add_font_dir(engine: *const GtEngine, path: *const u8, len: usize) -> GtResult {
    guard_result("gt_engine_add_font_dir", || {
        let Some(engine) = engine.as_ref() else { return GtResult::err(GT_ERR_INVALID_ARG, "null engine") };
        let path = match text_arg(path, len, "font folder") {
            Ok(p) if !p.is_empty() => p,
            Ok(_) => return GtResult::err(GT_ERR_INVALID_ARG, "font folder is empty"),
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        let mut state = lock(&engine.state);
        match state.builder.take() {
            Some(builder) => {
                state.builder = Some(builder.add_dir(Path::new(path)));
                GtResult::ok()
            }
            None => GtResult::err(GT_ERR_STATE, "fonts are already built: a world has been made"),
        }
    })
}

/// Sets where packages come from: the cache for downloaded `@preview` packages, the user's
/// own packages (`local_dir`, may be null) and whether a missing `@preview` package may be
/// downloaded. Takes effect for worlds made afterwards.
///
/// # Safety
/// The strings must point to their stated number of readable bytes; `engine` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_engine_set_packages(
    engine: *const GtEngine,
    cache_dir: *const u8,
    cache_len: usize,
    local_dir: *const u8,
    local_len: usize,
    allow_network: bool,
) -> GtResult {
    guard_result("gt_engine_set_packages", || {
        let Some(engine) = engine.as_ref() else { return GtResult::err(GT_ERR_INVALID_ARG, "null engine") };
        let cache = match text_arg(cache_dir, cache_len, "package cache folder") {
            Ok(c) if !c.is_empty() => c,
            Ok(_) => return GtResult::err(GT_ERR_INVALID_ARG, "package cache folder is empty"),
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        let local = match text_arg(local_dir, local_len, "local packages folder") {
            Ok("") => None,
            Ok(l) => Some(l.into()),
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        let packages = Packages::new(PackagesConfig { cache_dir: cache.into(), local_dir: local, allow_network });
        lock(&engine.state).packages = Some(Arc::new(packages));
        GtResult::ok()
    })
}

/// How many font faces the engine has (this freezes the font set). -1 if `engine` is null.
///
/// # Safety
/// `engine` must be a live engine.
#[no_mangle]
pub unsafe extern "C" fn gt_engine_font_count(engine: *const GtEngine) -> i64 {
    guard(
        "gt_engine_font_count",
        || match engine.as_ref() {
            Some(engine) => frozen_fonts(engine).len() as i64,
            None => -1,
        },
        |_| -1,
    )
}

fn frozen_fonts(engine: &GtEngine) -> Arc<Fonts> {
    let mut state = lock(&engine.state);
    if let Some(fonts) = &state.fonts {
        return fonts.clone();
    }
    let fonts = Arc::new(state.builder.take().unwrap_or_default().add_embedded().build());
    state.fonts = Some(fonts.clone());
    fonts
}

/// Trims the compiler's memoization cache. Call it after a compilation, and with 0 to drop
/// everything when memory is short. `max_age` counts compilations a cached result may go
/// unused (Typst's own tools use 10).
#[no_mangle]
pub extern "C" fn gt_evict(max_age: u32) {
    guard("gt_evict", || comemo::evict(max_age as usize), |_| ())
}

// MARK: - World

/// Makes a world over the project folder `root` whose main file is `main` (a path inside
/// it; it may exist only as an overlay). On success `*out_world` is the handle, to free with
/// `gt_world_free`; on failure it is null. This freezes the engine's font set.
///
/// # Safety
/// The strings must point to their stated number of readable bytes; `engine` must be live;
/// `out_world` must be writable.
#[no_mangle]
pub unsafe extern "C" fn gt_world_new(
    engine: *const GtEngine,
    root: *const u8,
    root_len: usize,
    main: *const u8,
    main_len: usize,
    out_world: *mut *mut GtWorld,
) -> GtResult {
    if out_world.is_null() {
        return GtResult::err(GT_ERR_INVALID_ARG, "null out_world");
    }
    *out_world = ptr::null_mut();
    guard_result("gt_world_new", || {
        let Some(engine) = engine.as_ref() else { return GtResult::err(GT_ERR_INVALID_ARG, "null engine") };
        let root = match text_arg(root, root_len, "project folder") {
            Ok(r) if !r.is_empty() => r,
            Ok(_) => return GtResult::err(GT_ERR_INVALID_ARG, "project folder is empty"),
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        let main = match text_arg(main, main_len, "main file") {
            Ok(m) if !m.is_empty() => m,
            Ok(_) => return GtResult::err(GT_ERR_INVALID_ARG, "main file is empty"),
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        let fonts = frozen_fonts(engine);
        let packages = lock(&engine.state).packages.clone();
        let mut world = match GlossaWorld::with_fonts(Path::new(root), main, fonts) {
            Ok(world) => world,
            Err(error) => return world_error(error),
        };
        if let Some(packages) = packages {
            world = world.with_packages(packages);
        }
        *out_world = Box::into_raw(Box::new(GtWorld { world: RwLock::new(world), last_document: Mutex::new(None) }));
        GtResult::ok()
    })
}

/// # Safety
/// `world` must come from `gt_world_new`, be freed once, and not be used afterwards.
#[no_mangle]
pub unsafe extern "C" fn gt_world_free(world: *mut GtWorld) {
    guard(
        "gt_world_free",
        || {
            if !world.is_null() {
                drop(Box::from_raw(world));
            }
        },
        |_| (),
    )
}

/// Runs `action` on a live world with the path argument read from `path`/`len`.
unsafe fn with_world_path(
    name: &'static str,
    world: *const GtWorld,
    path: *const u8,
    len: usize,
    action: impl FnOnce(&GtWorld, &str) -> Result<(), WorldError>,
) -> GtResult {
    guard_result(name, || {
        let Some(world) = world.as_ref() else { return GtResult::err(GT_ERR_INVALID_ARG, "null world") };
        let path = match text_arg(path, len, "path") {
            Ok(p) => p,
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        match action(world, path) {
            Ok(()) => GtResult::ok(),
            Err(error) => world_error(error),
        }
    })
}

/// Chooses another main file (a path inside the project).
///
/// # Safety
/// `path` must point to `len` readable bytes; `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_set_main(world: *const GtWorld, path: *const u8, len: usize) -> GtResult {
    with_world_path("gt_world_set_main", world, path, len, |w, p| {
        w.world.write().unwrap_or_else(|e| e.into_inner()).set_main(p)
    })
}

/// Replaces a file's contents with `text`, in memory only: the file on disk is not touched.
///
/// # Safety
/// The strings must point to their stated number of readable bytes; `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_set_overlay(
    world: *const GtWorld,
    path: *const u8,
    path_len: usize,
    text: *const u8,
    text_len: usize,
) -> GtResult {
    guard_result("gt_world_set_overlay", || {
        let text = match text_arg(text, text_len, "text") {
            Ok(t) => t,
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        with_world_path("gt_world_set_overlay", world, path, path_len, |w, p| {
            w.world.read().unwrap_or_else(|e| e.into_inner()).set_overlay(p, text)
        })
    })
}

/// Drops the unsaved text of a file: it is read from disk again.
///
/// # Safety
/// `path` must point to `len` readable bytes; `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_remove_overlay(world: *const GtWorld, path: *const u8, len: usize) -> GtResult {
    with_world_path("gt_world_remove_overlay", world, path, len, |w, p| {
        w.world.read().unwrap_or_else(|e| e.into_inner()).remove_overlay(p)
    })
}

/// Tells the world a file changed on disk, so it is read again. An overlay on it stays.
///
/// # Safety
/// `path` must point to `len` readable bytes; `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_invalidate(world: *const GtWorld, path: *const u8, len: usize) -> GtResult {
    with_world_path("gt_world_invalidate", world, path, len, |w, p| {
        w.world.read().unwrap_or_else(|e| e.into_inner()).invalidate(&[p]);
        Ok(())
    })
}

/// Compiles the project to a PDF. See [`GtCompileOutput`]. Not cancellable: it returns when
/// done. Free the result with `gt_compile_output_free`.
///
/// # Safety
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_compile(world: *const GtWorld, generation: u64) -> GtCompileOutput {
    guard(
        "gt_world_compile",
        || match world.as_ref() {
            Some(world) => compile(world, generation),
            None => GtCompileOutput::failure(generation, GT_ERR_INVALID_ARG, "null world"),
        },
        |message| GtCompileOutput::failure(generation, GT_ERR_PANIC, message),
    )
}

fn compile(handle: &GtWorld, generation: u64) -> GtCompileOutput {
    compile_with(handle, generation, &typst_pdf::PdfOptions::default())
}

/// The options that make a PDF of `standard`, or why there are none.
fn pdf_options(standard: u32) -> Result<typst_pdf::PdfOptions, String> {
    use typst_pdf::PdfStandard;
    let list: &[PdfStandard] = match standard {
        GT_PDF_STANDARD_DEFAULT => &[],
        GT_PDF_STANDARD_A_2B => &[PdfStandard::A_2b],
        GT_PDF_STANDARD_A_3B => &[PdfStandard::A_3b],
        GT_PDF_STANDARD_A_4 => &[PdfStandard::A_4],
        other => return Err(format!("unknown PDF standard {other}")),
    };
    let standards = typst_pdf::PdfStandards::new(list).map_err(|e| e.message().to_string())?;
    // The time of the export: the archival standards refuse a PDF with no date.
    Ok(typst_pdf::PdfOptions { standards, timestamp: crate::export::now(), ..typst_pdf::PdfOptions::default() })
}

fn compile_with(handle: &GtWorld, generation: u64, options: &typst_pdf::PdfOptions) -> GtCompileOutput {
    let started = Instant::now();
    let world = handle.world.read().unwrap_or_else(|e| e.into_inner());
    let warned = typst::compile::<PagedDocument>(&*world);
    let (status, pdf, list, document) = match warned.output {
        Ok(document) => match typst_pdf::pdf(&document, options) {
            Ok(bytes) => (GT_OK, bytes, collect(&*world, &[], &warned.warnings), Some(document)),
            Err(errors) => (GT_ERR_COMPILE, Vec::new(), collect(&*world, &errors, &warned.warnings), None),
        },
        Err(errors) => (GT_ERR_COMPILE, Vec::new(), collect(&*world, &errors, &warned.warnings), None),
    };
    let pages = document.as_ref().map_or(0, |d| d.pages().len() as u32);
    if let Some(document) = document {
        *lock(&handle.last_document) = Some(document);
    }
    GtCompileOutput {
        status,
        generation,
        pages,
        duration_micros: started.elapsed().as_micros() as u64,
        pdf: GtBuffer::from_bytes(pdf),
        diagnostics: GtBuffer::from_text(diagnostics_json(&list, false)),
        error: GtBuffer::EMPTY,
    }
}

/// Compiles the world's current text and makes its PDF as `standard` (`GT_PDF_STANDARD_*`): what Export PDF
/// writes. Like `gt_world_compile` it answers `GT_OK` with the PDF, or `GT_ERR_COMPILE` with the diagnostics when the
/// document has errors (and, for an archival standard, when the document cannot conform to it: the diagnostics say
/// what stands in the way). It also becomes the last good preview, as a compilation does. An unknown standard is
/// `GT_ERR_INVALID_ARG`.
///
/// # Safety
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_export_pdf(world: *const GtWorld, generation: u64, standard: u32) -> GtCompileOutput {
    guard(
        "gt_world_export_pdf",
        || match world.as_ref() {
            Some(world) => match pdf_options(standard) {
                Ok(options) => compile_with(world, generation, &options),
                Err(message) => GtCompileOutput::failure(generation, GT_ERR_INVALID_ARG, message),
            },
            None => GtCompileOutput::failure(generation, GT_ERR_INVALID_ARG, "null world"),
        },
        |message| GtCompileOutput::failure(generation, GT_ERR_PANIC, message),
    )
}

/// What a click at (`x`, `y`) points on `page` of the last good preview (pages from 1,
/// points from the top-left). The JSON is described at `target_to_json`; `null` means nowhere.
/// The preview is kept while the source has errors, and is resolved against the source as it
/// is now: exact for text the edits did not touch, best effort elsewhere.
///
/// # Safety
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_jump_from_click(world: *const GtWorld, page: u32, x: f64, y: f64) -> GtResult {
    guard_result("gt_world_jump_from_click", || {
        let Some(handle) = world.as_ref() else { return GtResult::err(GT_ERR_INVALID_ARG, "null world") };
        let world = handle.world.read().unwrap_or_else(|e| e.into_inner());
        let document = lock(&handle.last_document);
        let target = document.as_ref().and_then(|d| from_click(&world, d, page as usize, x, y));
        GtResult::json(target_to_json(target.as_ref(), false))
    })
}

/// Where the text at byte `offset` of `file` is in the last good preview. The JSON is
/// described at `positions_to_json`; an empty list means nowhere. `offset` is read in the
/// source as it is now, so it is meaningful for text before any pending edit.
///
/// # Safety
/// `file` must point to `len` readable bytes; `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_jump_from_cursor(
    world: *const GtWorld,
    file: *const u8,
    len: usize,
    offset: usize,
) -> GtResult {
    guard_result("gt_world_jump_from_cursor", || {
        let Some(handle) = world.as_ref() else { return GtResult::err(GT_ERR_INVALID_ARG, "null world") };
        let file = match text_arg(file, len, "file") {
            Ok(f) => f,
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        let world = handle.world.read().unwrap_or_else(|e| e.into_inner());
        let document = lock(&handle.last_document);
        let positions = document.as_ref().map(|d| from_cursor(&world, d, file, offset)).unwrap_or_default();
        GtResult::json(positions_to_json(&positions, false))
    })
}

/// What can be typed at byte `offset` of `file`, as JSON (`autocomplete.rs`). It reads the
/// world's current text of the file (set the unsaved text with `gt_world_set_overlay` first) and
/// the last good preview. `completions` is `null` when there is nothing to offer. `explicit` is
/// non-zero for a completion asked for with a key instead of one that came from typing.
///
/// # Safety
/// `file` must point to `len` readable bytes; `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn gt_world_complete(
    world: *const GtWorld,
    file: *const u8,
    len: usize,
    offset: usize,
    explicit: u8,
) -> GtResult {
    guard_result("gt_world_complete", || {
        let Some(handle) = world.as_ref() else { return GtResult::err(GT_ERR_INVALID_ARG, "null world") };
        let file = match text_arg(file, len, "file") {
            Ok(f) => f,
            Err(e) => return GtResult::err(GT_ERR_INVALID_ARG, e),
        };
        let world = handle.world.read().unwrap_or_else(|e| e.into_inner());
        let document = lock(&handle.last_document);
        let result = complete(&world, document.as_ref(), file, offset, explicit != 0);
        GtResult::json(completions_json(result.as_ref(), false))
    })
}

// MARK: - Highlighting

/// The syntax-highlighting spans of `text` as JSON (`highlight.rs`). Needs no engine.
///
/// # Safety
/// `text` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn gt_highlight(text: *const u8, len: usize) -> GtResult {
    guard_result("gt_highlight", || match text_arg(text, len, "text") {
        Ok(text) => GtResult::json(highlight_json(&highlight(text), false)),
        Err(e) => GtResult::err(GT_ERR_INVALID_ARG, e),
    })
}

/// Like `gt_highlight`, only the spans in bytes `start..end`, cut to them.
///
/// # Safety
/// `text` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn gt_highlight_range(text: *const u8, len: usize, start: usize, end: usize) -> GtResult {
    guard_result("gt_highlight_range", || match text_arg(text, len, "text") {
        Ok(text) => GtResult::json(highlight_json(&highlight_range(text, start..end), false)),
        Err(e) => GtResult::err(GT_ERR_INVALID_ARG, e),
    })
}

// MARK: - Releasing what was returned

/// Releases a buffer returned by this library.
///
/// # Safety
/// `buffer` must come from this library and not have been freed.
#[no_mangle]
pub unsafe extern "C" fn gt_buffer_free(buffer: GtBuffer) {
    guard("gt_buffer_free", || { let mut b = buffer; b.release() }, |_| ())
}

/// Releases a `GtResult`.
///
/// # Safety
/// `result` must come from this library and not have been freed.
#[no_mangle]
pub unsafe extern "C" fn gt_result_free(result: GtResult) {
    guard(
        "gt_result_free",
        || {
            let mut r = result;
            r.data.release();
            r.error.release();
        },
        |_| (),
    )
}

/// Releases a `GtCompileOutput`.
///
/// # Safety
/// `output` must come from this library and not have been freed.
#[no_mangle]
pub unsafe extern "C" fn gt_compile_output_free(output: GtCompileOutput) {
    guard(
        "gt_compile_output_free",
        || {
            let mut o = output;
            o.pdf.release();
            o.diagnostics.release();
            o.error.release();
        },
        |_| (),
    )
}

// MARK: - Panic injection (unit tests only)

#[cfg(test)]
pub(crate) mod test_hooks {
    use std::cell::Cell;

    thread_local! {
        static PANIC_AT: Cell<Option<&'static str>> = const { Cell::new(None) };
    }

    /// Makes the next call of the exported function `name` on this thread panic.
    pub(crate) fn panic_at(name: Option<&'static str>) {
        PANIC_AT.with(|c| c.set(name));
    }

    pub(crate) fn fire(name: &'static str) {
        if PANIC_AT.with(|c| c.get()) == Some(name) {
            panic!("injected panic");
        }
    }
}

#[cfg(test)]
mod tests {
    //! Every exported function that can panic is made to panic, one at a time, and must
    //! answer with a status instead of unwinding. The panic is injected at the top of the
    //! function's guard (see `test_hooks`), so this proves the guard is there and that what it
    //! returns is sane; `guard` itself is tested with real panics below.

    use super::*;

    struct Project(std::path::PathBuf);

    impl Project {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("glossa-typst-ffi-unit-{}-{:?}", std::process::id(), std::thread::current().id()));
            std::fs::create_dir_all(&path).unwrap();
            Project(path)
        }
    }

    impl Drop for Project {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn s(text: &str) -> (*const u8, usize) {
        (text.as_ptr(), text.len())
    }

    fn message(buffer: &GtBuffer) -> String {
        if buffer.ptr.is_null() {
            return String::new();
        }
        String::from_utf8_lossy(unsafe { slice::from_raw_parts(buffer.ptr, buffer.len) }).into_owned()
    }

    /// Calls `call` with the panic injected into `name`, and checks it answered `GT_ERR_PANIC`
    /// naming the function. Then calls it again without the injection: it must work as before.
    fn panics_into_a_status(name: &'static str, mut call: impl FnMut() -> GtResult, works_after: impl Fn(&GtResult) -> bool) {
        test_hooks::panic_at(Some(name));
        let failed = call();
        test_hooks::panic_at(None);
        assert_eq!(failed.status, GT_ERR_PANIC, "{name}");
        let text = message(&failed.error);
        assert!(text.contains(name) && text.contains("injected panic"), "{name}: {text}");
        unsafe { gt_result_free(failed) };

        let again = call();
        assert!(works_after(&again), "{name} is not usable after a caught panic: status {}", again.status);
        unsafe { gt_result_free(again) };
    }

    fn ok(result: &GtResult) -> bool {
        result.status == GT_OK
    }

    #[test]
    fn every_exported_function_turns_a_panic_into_a_status() {
        let project = Project::new();
        let (root, root_len) = s(project.0.to_str().unwrap());
        unsafe {
            // Handles. `gt_engine_new` has no status: its neutral value is null.
            test_hooks::panic_at(Some("gt_engine_new"));
            assert!(gt_engine_new().is_null());
            test_hooks::panic_at(None);
            let engine = gt_engine_new();
            assert!(!engine.is_null());

            let (dir, dir_len) = s("/definitely/not/a/font/folder");
            panics_into_a_status("gt_engine_add_font_dir", || gt_engine_add_font_dir(engine, dir, dir_len), ok);
            let (cache, cache_len) = s("/tmp/glossa-typst-ffi-unit-cache");
            panics_into_a_status("gt_engine_set_packages", || gt_engine_set_packages(engine, cache, cache_len, ptr::null(), 0, false), ok);

            test_hooks::panic_at(Some("gt_engine_font_count"));
            assert_eq!(gt_engine_font_count(engine), -1);
            test_hooks::panic_at(None);
            assert!(gt_engine_font_count(engine) > 0);

            let (main, main_len) = s("main.typ");
            let mut world: *mut GtWorld = ptr::null_mut();
            panics_into_a_status(
                "gt_world_new",
                || {
                    let r = gt_world_new(engine, root, root_len, main, main_len, &mut world);
                    if r.status == GT_OK {
                        gt_world_free(world);
                    }
                    r
                },
                ok,
            );
            let mut world: *mut GtWorld = ptr::null_mut();
            assert_eq!(gt_world_new(engine, root, root_len, main, main_len, &mut world).status, GT_OK);

            panics_into_a_status("gt_world_set_main", || gt_world_set_main(world, main, main_len), ok);
            let (text, text_len) = s("= Hello");
            panics_into_a_status("gt_world_set_overlay", || gt_world_set_overlay(world, main, main_len, text, text_len), ok);
            panics_into_a_status("gt_world_invalidate", || gt_world_invalidate(world, main, main_len), ok);
            panics_into_a_status("gt_world_remove_overlay", || gt_world_remove_overlay(world, main, main_len), ok);
            assert_eq!(gt_world_set_overlay(world, main, main_len, text, text_len).status, GT_OK);

            // The compilation returns its own struct.
            test_hooks::panic_at(Some("gt_world_compile"));
            let failed = gt_world_compile(world, 41);
            test_hooks::panic_at(None);
            assert_eq!((failed.status, failed.generation, failed.pages), (GT_ERR_PANIC, 41, 0));
            assert!(failed.pdf.ptr.is_null() && failed.diagnostics.ptr.is_null());
            assert!(message(&failed.error).contains("gt_world_compile"));
            gt_compile_output_free(failed);
            let good = gt_world_compile(world, 42);
            assert_eq!((good.status, good.generation, good.pages), (GT_OK, 42, 1));
            gt_compile_output_free(good);

            panics_into_a_status("gt_world_jump_from_click", || gt_world_jump_from_click(world, 1, 10.0, 10.0), ok);
            let (file, file_len) = s("main.typ");
            panics_into_a_status("gt_world_jump_from_cursor", || gt_world_jump_from_cursor(world, file, file_len, 2), ok);
            test_hooks::panic_at(Some("gt_world_export_pdf"));
            let failed_export = gt_world_export_pdf(world, 9, GT_PDF_STANDARD_DEFAULT);
            assert_eq!(failed_export.status, GT_ERR_PANIC);
            assert_eq!(failed_export.generation, 9);
            gt_compile_output_free(failed_export);
            test_hooks::panic_at(None);
            panics_into_a_status("gt_world_complete", || gt_world_complete(world, file, file_len, 2, 0), ok);
            let (code, code_len) = s("#let a = 1");
            panics_into_a_status("gt_highlight", || gt_highlight(code, code_len), ok);
            panics_into_a_status("gt_highlight_range", || gt_highlight_range(code, code_len, 0, 4), ok);

            // Functions that return nothing must at least not unwind.
            test_hooks::panic_at(Some("gt_evict"));
            gt_evict(10);
            test_hooks::panic_at(Some("gt_buffer_free"));
            gt_buffer_free(GtBuffer::EMPTY);
            test_hooks::panic_at(Some("gt_result_free"));
            gt_result_free(GtResult::ok());
            test_hooks::panic_at(Some("gt_compile_output_free"));
            gt_compile_output_free(GtCompileOutput::failure(0, GT_OK, ""));
            test_hooks::panic_at(Some("gt_world_free"));
            gt_world_free(ptr::null_mut());
            test_hooks::panic_at(Some("gt_engine_free"));
            gt_engine_free(ptr::null_mut());
            test_hooks::panic_at(None);

            gt_world_free(world);
            gt_engine_free(engine);
        }
    }

    #[test]
    fn guard_turns_real_panics_of_either_kind_into_the_failure_value() {
        let from_str = guard("probe", || -> String { panic!("a static message") }, |m| m);
        assert_eq!(from_str, "internal panic in probe: a static message");
        let from_string = guard("probe", || -> String { panic!("{}", String::from("a formatted message")) }, |m| m);
        assert_eq!(from_string, "internal panic in probe: a formatted message");
        let opaque = guard("probe", || -> String { std::panic::panic_any(7_u32) }, |m| m);
        assert_eq!(opaque, "internal panic in probe: unknown panic");
        assert_eq!(guard("probe", || 5, |_| 0), 5, "no panic, no change");
    }

    #[test]
    fn a_hook_aimed_at_one_function_leaves_the_others_alone() {
        test_hooks::panic_at(Some("gt_highlight"));
        let other = unsafe { gt_highlight_range(b"#let".as_ptr(), 4, 0, 4) };
        test_hooks::panic_at(None);
        assert_eq!(other.status, GT_OK);
        unsafe { gt_result_free(other) };
    }
}
