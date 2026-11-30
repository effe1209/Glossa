//! The font set shared by every world.
//!
//! Building it is the expensive part (a Mac's system fonts are some 800 faces and took
//! about 1.2 s in the M0 spike), so it is done once, by whoever owns the engine, and
//! handed to every [`GlossaWorld`](crate::GlossaWorld) as an `Arc<Fonts>`.
//!
//! Two decisions, both about not paying for what is never used:
//! - **Fonts load on demand.** Scanning reads each file once for its metadata and then
//!   lets go of the bytes; a face is read again only when a document asks for it.
//! - **Scanning is ours, not `typst-kit`'s.** Its `scan-fonts` feature would pull
//!   `fontdb`, `memmap2` and more into the build, and we need only a bounded walk that
//!   never follows a symlinked folder. The lazy store itself is `typst-kit`'s.
//!
//! Order matters: when two faces match equally, the one added first wins. Add the
//! user's folders before the system's and the embedded fonts last.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};

use typst::foundations::Bytes;
use typst::text::{Font, FontBook, FontInfo};
use typst::utils::LazyHash;
use typst_kit::fonts::{FontPath, FontStore};

/// How deep below a font folder the scan looks. Bounds the walk on a huge or odd tree.
const MAX_DEPTH: usize = 8;

/// The font files Typst can read.
const EXTENSIONS: &[&str] = &["ttf", "otf", "ttc", "otc"];

/// The standard macOS font folders. The user's own folder (`~/Library/Fonts`) is not
/// listed: inside the sandbox "home" is the container, so the app passes the real path.
pub const SYSTEM_FONT_DIRS: &[&str] = &["/System/Library/Fonts", "/Library/Fonts"];

/// What scanning one folder found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirScan {
    pub path: PathBuf,
    /// `Err` holds the reason the folder itself could not be read.
    pub outcome: Result<DirStats, String>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DirStats {
    /// Font faces added from this folder (a collection counts every face).
    pub faces: usize,
    /// Files with a font extension that held no readable font.
    pub skipped: usize,
}

/// An immutable, shareable set of fonts with its font book.
pub struct Fonts {
    store: FontStore,
    count: usize,
    report: Vec<DirScan>,
}

impl Fonts {
    /// The embedded fonts alone, built once per process and shared.
    pub fn embedded() -> Arc<Fonts> {
        static EMBEDDED: OnceLock<Arc<Fonts>> = OnceLock::new();
        EMBEDDED.get_or_init(|| Arc::new(FontsBuilder::new().add_embedded().build())).clone()
    }

    /// The metadata of every face, in the order they were added.
    pub fn book(&self) -> &LazyHash<FontBook> {
        self.store.book()
    }

    /// The face at `index` of the book, read from disk the first time it is asked for.
    /// `None` if its file has gone or no longer holds that face.
    pub fn font(&self, index: usize) -> Option<Font> {
        self.store.font(index)
    }

    /// How many faces there are.
    pub fn len(&self) -> usize {
        self.count
    }

    pub fn is_empty(&self) -> bool {
        self.count == 0
    }

    /// What each folder given to the builder yielded, in the order given.
    pub fn report(&self) -> &[DirScan] {
        &self.report
    }
}

/// Collects fonts in priority order, then freezes them into [`Fonts`].
pub struct FontsBuilder {
    store: FontStore,
    count: usize,
    report: Vec<DirScan>,
    seen: HashSet<PathBuf>,
}

impl Default for FontsBuilder {
    fn default() -> Self {
        Self::new()
    }
}

impl FontsBuilder {
    pub fn new() -> Self {
        Self { store: FontStore::new(), count: 0, report: Vec::new(), seen: HashSet::new() }
    }

    /// Adds the fonts built into the binary: Libertinus Serif, New Computer Modern
    /// (and its Math) and DejaVu Sans Mono.
    pub fn add_embedded(mut self) -> Self {
        for data in typst_assets::fonts() {
            for font in Font::iter(Bytes::new(data)) {
                let info = font.info().clone();
                self.store.push((font, info));
                self.count += 1;
            }
        }
        self
    }

    /// Adds every font file under `dir`, looking `MAX_DEPTH` levels down and in file-name
    /// order, so the result is the same on every run. A folder that cannot be read is
    /// recorded in the [report](Fonts::report) and otherwise ignored. Symlinked folders
    /// are not followed; the same folder added twice is read once.
    pub fn add_dir(mut self, dir: &Path) -> Self {
        let key = dir.canonicalize().unwrap_or_else(|_| dir.to_path_buf());
        if !self.seen.insert(key) {
            return self;
        }
        let mut found = Vec::new();
        let mut stats = DirStats::default();
        let outcome = match scan_dir(dir, 0, &mut found, &mut stats) {
            Ok(()) => {
                stats.faces = found.len();
                Ok(stats)
            }
            Err(e) => Err(e.to_string()),
        };
        self.count += found.len();
        self.store.extend(found);
        self.report.push(DirScan { path: dir.to_path_buf(), outcome });
        self
    }

    pub fn build(self) -> Fonts {
        Fonts { store: self.store, count: self.count, report: self.report }
    }
}

fn has_font_extension(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| EXTENSIONS.iter().any(|x| e.eq_ignore_ascii_case(x)))
}

/// Reads the metadata of every face under `dir`. Only the top folder's failure is an
/// error; an unreadable subfolder or file is skipped.
fn scan_dir(
    dir: &Path,
    depth: usize,
    out: &mut Vec<(FontPath, FontInfo)>,
    stats: &mut DirStats,
) -> std::io::Result<()> {
    let mut entries: Vec<_> = fs::read_dir(dir)?.filter_map(Result::ok).collect();
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        // Hidden files include macOS's `._name.ttf` resource forks, which are not fonts.
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let path = entry.path();
        let Ok(meta) = fs::symlink_metadata(&path) else { continue };
        if meta.is_dir() {
            if depth < MAX_DEPTH {
                let _ = scan_dir(&path, depth + 1, out, stats);
            }
            continue;
        }
        if !has_font_extension(&path) {
            continue;
        }
        let Ok(data) = fs::read(&path) else {
            stats.skipped += 1;
            continue;
        };
        let before = out.len();
        for font in Font::iter(Bytes::new(data)) {
            out.push((FontPath { path: path.clone(), index: font.index() }, font.info().clone()));
        }
        if out.len() == before {
            stats.skipped += 1;
        }
    }
    Ok(())
}
