//! `GlossaWorld`: the file system Typst compiles against.
//!
//! Three rules shape it:
//! 1. **Unsaved text wins.** An *overlay* replaces a file's contents in memory, so the
//!    editor's buffer is compiled without ever being written to disk (ADR-T05).
//! 2. **Nothing outside the project root is readable.** Every disk read is resolved to
//!    its real path first (so `..` and symlinks cannot escape) and refused unless it
//!    lies inside the root. A path starting with `/` is relative to the root, as in Typst.
//! 3. **Reads are cached until invalidated.** Sources keep their parse across edits
//!    (`Source::replace`), which is what makes recompilation incremental; a file that
//!    changed on disk is picked up after [`GlossaWorld::invalidate`].
//!
//! Fonts come from a shared [`Fonts`] built once by the engine. Packages come from
//! [`Packages`] when the app gives the world one, and are reported as not found otherwise;
//! their files are confined to the package's own folder exactly like the project's.

use std::collections::{HashMap, HashSet};
use std::fmt;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

use typst::diag::{FileError, FileResult, PackageError};
use typst::foundations::{Bytes, Datetime, Duration};
use typst::syntax::package::PackageSpec;
use typst::syntax::{FileId, RootedPath, Source, VirtualPath, VirtualRoot};
use typst::text::{Font, FontBook};

use typst::utils::LazyHash;
use typst::{Library, LibraryExt, World};

use crate::fonts::Fonts;
use crate::packages::Packages;

/// Why a world, or a path given to it, was refused.
#[derive(Debug)]
pub enum WorldError {
    /// The project root could not be opened (missing, or not accessible).
    Root { path: PathBuf, source: io::Error },
    /// A path given to the world is not a valid project path (for example it
    /// climbs out of the root, or uses a backslash).
    InvalidPath { path: String, reason: String },
}

impl fmt::Display for WorldError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            WorldError::Root { path, source } => {
                write!(f, "cannot open the project folder {}: {source}", path.display())
            }
            WorldError::InvalidPath { path, reason } => write!(f, "invalid project path {path:?}: {reason}"),
        }
    }
}

impl std::error::Error for WorldError {}

#[derive(Default)]
struct State {
    /// Unsaved text, by file. Authoritative over the disk for as long as it is set.
    overlays: HashMap<FileId, String>,
    /// Parsed sources (from an overlay or from disk).
    sources: HashMap<FileId, Source>,
    /// Raw bytes read from disk for non-source files.
    files: HashMap<FileId, Bytes>,
    /// The canonical folder of each package already obtained. A failure is not kept, so
    /// a retry (back online, package installed) is tried again.
    package_roots: HashMap<PackageSpec, PathBuf>,
}

pub struct GlossaWorld {
    root: PathBuf,
    main: FileId,
    library: LazyHash<Library>,
    fonts: Arc<Fonts>,
    packages: Option<Arc<Packages>>,
    state: Mutex<State>,
}

/// The id of a project file given its path relative to the root.
fn project_id(rel: &str) -> Result<FileId, WorldError> {
    let invalid = |reason: String| WorldError::InvalidPath { path: rel.to_string(), reason };
    let vpath = VirtualPath::new(format!("/{}", rel.trim_start_matches('/')))
        .map_err(|e| invalid(format!("{e:?}")))?;
    Ok(FileId::new(RootedPath::new(VirtualRoot::Project, vpath)))
}

impl GlossaWorld {
    /// A world over the project at `root`, whose main file is `main` (relative to `root`),
    /// with the embedded fonts only. The main file does not have to exist on disk: an
    /// overlay can supply it.
    pub fn new(root: &Path, main: &str) -> Result<Self, WorldError> {
        Self::with_fonts(root, main, Fonts::embedded())
    }

    /// Like [`new`](Self::new), with the fonts the engine built once and shares.
    pub fn with_fonts(root: &Path, main: &str, fonts: Arc<Fonts>) -> Result<Self, WorldError> {
        let root = root
            .canonicalize()
            .map_err(|source| WorldError::Root { path: root.to_path_buf(), source })?;
        let main = project_id(main)?;
        Ok(Self {
            root,
            main,
            library: LazyHash::new(Library::default()),
            fonts,
            packages: None,
            state: Mutex::new(State::default()),
        })
    }

    /// The caches. A panic that was caught somewhere else (the C ABI catches them all) while
    /// this was held must not make the world unusable: everything in it can be read again
    /// from disk, so a poisoned lock is simply taken over.
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Lets the world fetch packages from `packages`. Without it every package is not found.
    pub fn with_packages(mut self, packages: Arc<Packages>) -> Self {
        self.packages = Some(packages);
        self
    }

    /// The canonical project root every read is confined to.
    pub fn root(&self) -> &Path {
        &self.root
    }

    /// The id of the file at `rel` (relative to the root).
    pub fn file_id(&self, rel: &str) -> Result<FileId, WorldError> {
        project_id(rel)
    }

    /// Chooses another main file. Overlays and caches are kept.
    pub fn set_main(&mut self, rel: &str) -> Result<(), WorldError> {
        self.main = project_id(rel)?;
        Ok(())
    }

    /// Replaces the contents of `rel` with `text`, in memory only.
    pub fn set_overlay(&self, rel: &str, text: &str) -> Result<(), WorldError> {
        let id = project_id(rel)?;
        let mut state = self.state();
        match state.sources.get_mut(&id) {
            // Keep the parse: `replace` re-parses only what changed.
            Some(source) => {
                source.replace(text);
            }
            None => {
                state.sources.insert(id, Source::new(id, text.to_string()));
            }
        }
        state.overlays.insert(id, text.to_string());
        Ok(())
    }

    /// Drops the overlay on `rel`: the file is read from disk again.
    pub fn remove_overlay(&self, rel: &str) -> Result<(), WorldError> {
        let id = project_id(rel)?;
        let mut state = self.state();
        if state.overlays.remove(&id).is_some() {
            state.sources.remove(&id);
            state.files.remove(&id);
        }
        Ok(())
    }

    /// Whether `rel` currently has unsaved text.
    pub fn has_overlay(&self, rel: &str) -> bool {
        project_id(rel).is_ok_and(|id| self.state().overlays.contains_key(&id))
    }

    /// Forgets what was read from disk for these files, so the next compilation reads
    /// them again. An overlay is unsaved text, not a disk read, so it stays. Paths that
    /// are not valid project paths are ignored.
    pub fn invalidate(&self, rels: &[&str]) {
        let mut state = self.state();
        let ids: HashSet<FileId> = rels.iter().filter_map(|rel| project_id(rel).ok()).collect();
        for id in ids {
            state.files.remove(&id);
            if !state.overlays.contains_key(&id) {
                state.sources.remove(&id);
            }
        }
    }

    /// Reads a project or package file from disk, refusing anything that resolves outside
    /// the folder it belongs to.
    fn read_disk(&self, id: FileId) -> FileResult<Vec<u8>> {
        match id.root() {
            VirtualRoot::Project => read_confined(&self.root, id.vpath()),
            VirtualRoot::Package(spec) => read_confined(&self.package_root(spec)?, id.vpath()),
        }
    }

    /// The canonical folder of `spec`, obtained (and maybe downloaded) on first use.
    fn package_root(&self, spec: &PackageSpec) -> FileResult<PathBuf> {
        let Some(packages) = &self.packages else {
            return Err(FileError::Package(PackageError::NotFound(spec.clone())));
        };
        if let Some(root) = self.state().package_roots.get(spec) {
            return Ok(root.clone());
        }
        // Not holding the lock: this can be a download.
        let folder = packages.obtain(spec).map_err(FileError::Package)?;
        let root = folder.canonicalize().map_err(|e| FileError::from_io(e, &folder))?;
        self.state().package_roots.insert(spec.clone(), root.clone());
        Ok(root)
    }
}

/// Reads `vpath` inside `root`, which must be canonical. The real path decides, not the
/// spelling: it follows symlinks and `..`, and is refused unless it lies inside `root`.
fn read_confined(root: &Path, vpath: &VirtualPath) -> FileResult<Vec<u8>> {
    let path = vpath.realize(root).map_err(FileError::Realize)?;
    let real = path.canonicalize().map_err(|e| FileError::from_io(e, &path))?;
    if !real.starts_with(root) {
        return Err(FileError::AccessDenied);
    }
    if real.is_dir() {
        return Err(FileError::IsDirectory);
    }
    std::fs::read(&real).map_err(|e| FileError::from_io(e, &path))
}

impl World for GlossaWorld {
    fn library(&self) -> &LazyHash<Library> {
        &self.library
    }

    fn book(&self) -> &LazyHash<FontBook> {
        self.fonts.book()
    }

    fn main(&self) -> FileId {
        self.main
    }

    fn source(&self, id: FileId) -> FileResult<Source> {
        if let Some(source) = self.state().sources.get(&id) {
            return Ok(source.clone());
        }
        // Not holding the lock while reading: a slow disk must not block overlays.
        let text = String::from_utf8(self.read_disk(id)?).map_err(|_| FileError::InvalidUtf8)?;
        let mut state = self.state();
        Ok(state.sources.entry(id).or_insert_with(|| Source::new(id, text)).clone())
    }

    fn file(&self, id: FileId) -> FileResult<Bytes> {
        {
            let state = self.state();
            if let Some(text) = state.overlays.get(&id) {
                return Ok(Bytes::from_string(text.clone()));
            }
            if let Some(bytes) = state.files.get(&id) {
                return Ok(bytes.clone());
            }
        }
        let bytes = Bytes::new(self.read_disk(id)?);
        self.state().files.insert(id, bytes.clone());
        Ok(bytes)
    }

    fn font(&self, index: usize) -> Option<Font> {
        self.fonts.font(index)
    }

    /// Today's date. Without an explicit offset this is the UTC date: the local time
    /// zone is not consulted (a later refinement), so near midnight it can differ.
    fn today(&self, offset: Option<Duration>) -> Option<Datetime> {
        let now = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs() as i64;
        let shift = offset.map_or(0, |o| (o.hours() * 3600.0) as i64);
        let (year, month, day) = civil_from_days((now + shift).div_euclid(86_400));
        Datetime::from_ymd(year, month, day)
    }
}

/// The calendar date of a day count since 1970-01-01 (proleptic Gregorian).
fn civil_from_days(days: i64) -> (i32, u8, u8) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u8;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u8;
    let year = (yoe + era * 400 + i64::from(month <= 2)) as i32;
    (year, month, day)
}

#[cfg(test)]
mod tests {
    use super::{civil_from_days, GlossaWorld};

    #[test]
    fn a_world_keeps_working_after_a_panic_while_its_caches_were_locked() {
        let dir = std::env::temp_dir().join(format!("glossa-typst-poison-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let world = std::sync::Arc::new(GlossaWorld::new(&dir, "main.typ").unwrap());
        let shared = world.clone();
        let _ = std::thread::spawn(move || {
            let _held = shared.state.lock().unwrap();
            panic!("a panic with the lock held");
        })
        .join();
        assert!(world.state.is_poisoned());
        world.set_overlay("main.typ", "= Still works").unwrap();
        assert!(world.has_overlay("main.typ"));
        let id = world.file_id("main.typ").unwrap();
        use typst::World;
        assert_eq!(world.source(id).unwrap().text(), "= Still works");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn civil_dates_match_known_days() {
        assert_eq!(civil_from_days(0), (1970, 1, 1));
        assert_eq!(civil_from_days(-1), (1969, 12, 31));
        assert_eq!(civil_from_days(11_016), (2000, 2, 29)); // leap day
        assert_eq!(civil_from_days(20_088), (2024, 12, 31));
        assert_eq!(civil_from_days(20_725), (2026, 9, 29));
    }
}
