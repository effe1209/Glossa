//! Where packages come from: the cache and the user's folder, the network only when it is
//! allowed and only for what is missing, and package files confined to their own folder.

use std::any::Any;
use std::fs;
use std::io::{self, Read};
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use glossa_typst_core::packages::OFFLINE_MESSAGE;
use glossa_typst_core::{GlossaWorld, Packages, PackagesConfig};
use typst_kit::downloader::Downloader;
use typst_layout::PagedDocument;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-pkgs-test-{}-{}",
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

/// A downloader that never succeeds and remembers every address it was asked for.
#[derive(Clone, Default)]
struct RecordingDownloader(Arc<Mutex<Vec<String>>>);

impl RecordingDownloader {
    fn urls(&self) -> Vec<String> {
        self.0.lock().unwrap().clone()
    }
}

impl Downloader for RecordingDownloader {
    fn stream(&self, _key: &dyn Any, url: &str) -> io::Result<(Option<usize>, Box<dyn Read>)> {
        self.0.lock().unwrap().push(url.to_string());
        Err(io::Error::other("no route to host (test)"))
    }
}

/// Adds package `name` at `version` under `<root>/<namespace>/<name>/<version>`, exporting `greet`.
fn add_package(root: &Path, namespace: &str, name: &str, version: &str) -> PathBuf {
    let dir = root.join(namespace).join(name).join(version);
    fs::create_dir_all(&dir).unwrap();
    fs::write(
        dir.join("typst.toml"),
        format!("[package]\nname = \"{name}\"\nversion = \"{version}\"\nentrypoint = \"lib.typ\"\n"),
    )
    .unwrap();
    fs::write(dir.join("lib.typ"), "#let greet(who) = [Hello #who]").unwrap();
    dir
}

struct Setup {
    project: TempDir,
    cache: TempDir,
    local: TempDir,
}

impl Setup {
    fn new() -> Self {
        Setup { project: TempDir::new(), cache: TempDir::new(), local: TempDir::new() }
    }

    fn packages(&self, allow_network: bool, downloader: &RecordingDownloader) -> Arc<Packages> {
        Arc::new(Packages::with_downloader(
            PackagesConfig {
                cache_dir: self.cache.path().to_path_buf(),
                local_dir: Some(self.local.path().to_path_buf()),
                allow_network,
            },
            downloader.clone(),
        ))
    }

    fn world(&self, packages: Arc<Packages>, main: &str) -> GlossaWorld {
        self.project.write("main.typ", main);
        GlossaWorld::new(self.project.path(), "main.typ").unwrap().with_packages(packages)
    }
}

fn compile(world: &GlossaWorld) -> Result<usize, String> {
    match typst::compile::<PagedDocument>(world).output {
        Ok(doc) => Ok(doc.pages().len()),
        Err(errors) => Err(errors.iter().map(|e| e.message.to_string()).collect::<Vec<_>>().join(" | ")),
    }
}

const USE_PREVIEW: &str = "#import \"@preview/demo:1.0.0\": greet\n#greet(\"world\")";

// MARK: - The cache, offline

#[test]
fn a_package_already_in_the_cache_compiles_with_the_network_off() {
    let setup = Setup::new();
    add_package(setup.cache.path(), "preview", "demo", "1.0.0");
    let downloader = RecordingDownloader::default();
    let world = setup.world(setup.packages(false, &downloader), USE_PREVIEW);
    assert_eq!(compile(&world), Ok(1));
    assert!(downloader.urls().is_empty());
}

#[test]
fn a_missing_preview_package_offline_says_offline_and_touches_nothing() {
    let setup = Setup::new();
    let downloader = RecordingDownloader::default();
    let world = setup.world(setup.packages(false, &downloader), USE_PREVIEW);
    let error = compile(&world).unwrap_err();
    assert!(error.contains(OFFLINE_MESSAGE), "{error}");
    assert!(!error.contains("package not found"), "offline must not read as nonexistent: {error}");
    assert!(downloader.urls().is_empty(), "no attempt to reach the network");
    assert!(fs::read_dir(setup.cache.path()).unwrap().next().is_none(), "the cache stays empty");
}

#[test]
fn going_online_afterwards_is_tried_again_not_remembered_as_a_failure() {
    let setup = Setup::new();
    let offline = setup.world(setup.packages(false, &RecordingDownloader::default()), USE_PREVIEW);
    assert!(compile(&offline).is_err());

    // The package shows up in the cache (a download elsewhere, or the user installed it).
    add_package(setup.cache.path(), "preview", "demo", "1.0.0");
    assert_eq!(compile(&offline), Ok(1), "the same world finds it now");
}

// MARK: - The user's own folder

#[test]
fn the_local_namespace_comes_from_the_users_folder_and_is_never_downloaded() {
    let setup = Setup::new();
    add_package(setup.local.path(), "local", "mine", "0.1.0");
    let downloader = RecordingDownloader::default();
    let main = "#import \"@local/mine:0.1.0\": greet\n#greet(\"me\")";
    assert_eq!(compile(&setup.world(setup.packages(true, &downloader), main)), Ok(1));

    let missing = "#import \"@local/absent:1.0.0\": greet";
    let error = compile(&setup.world(setup.packages(true, &downloader), missing)).unwrap_err();
    assert!(error.contains("package not found"), "{error}");
    assert!(downloader.urls().is_empty(), "@local never goes to the network, even when allowed");
}

#[test]
fn the_users_folder_wins_over_the_cache() {
    let setup = Setup::new();
    let in_cache = add_package(setup.cache.path(), "preview", "demo", "1.0.0");
    fs::write(in_cache.join("lib.typ"), "#let greet(who) = [from the cache]").unwrap();
    let in_local = add_package(setup.local.path(), "preview", "demo", "1.0.0");
    fs::write(in_local.join("lib.typ"), "#let greet(who) = [from the user's folder]").unwrap();
    let packages = setup.packages(false, &RecordingDownloader::default());
    let root = packages.obtain(&"@preview/demo:1.0.0".parse().unwrap()).unwrap();
    assert_eq!(root, in_local);
}

// MARK: - The network, when allowed

#[test]
fn a_cached_package_never_goes_to_the_network_even_when_it_is_allowed() {
    let setup = Setup::new();
    add_package(setup.cache.path(), "preview", "demo", "1.0.0");
    let downloader = RecordingDownloader::default();
    let world = setup.world(setup.packages(true, &downloader), USE_PREVIEW);
    assert_eq!(compile(&world), Ok(1));
    assert!(downloader.urls().is_empty());
}

#[test]
fn a_missing_package_is_asked_for_from_packages_typst_org_over_https() {
    let setup = Setup::new();
    let downloader = RecordingDownloader::default();
    let packages = setup.packages(true, &downloader);
    assert_eq!(packages.registry_url(), Some("https://packages.typst.org"));

    let world = setup.world(packages, USE_PREVIEW);
    let error = compile(&world).unwrap_err();
    assert!(error.contains("failed to download package"), "{error}");
    assert!(!error.contains(OFFLINE_MESSAGE), "{error}");
    // Typst may read the file more than once while it reports the failure; what matters is
    // that every request goes to the one right address and nowhere else.
    let first = downloader.urls();
    assert!(!first.is_empty());
    assert!(first.iter().all(|u| u == "https://packages.typst.org/preview/demo-1.0.0.tar.gz"), "{first:?}");

    // A failure is not remembered: compiling again asks again.
    let _ = compile(&world);
    assert!(downloader.urls().len() > first.len());
}

#[test]
fn with_the_network_off_there_is_no_registry_at_all() {
    let setup = Setup::new();
    assert_eq!(setup.packages(false, &RecordingDownloader::default()).registry_url(), None);
}

#[test]
fn other_namespaces_are_not_downloaded() {
    let setup = Setup::new();
    let downloader = RecordingDownloader::default();
    let main = "#import \"@elsewhere/demo:1.0.0\": greet";
    let error = compile(&setup.world(setup.packages(true, &downloader), main)).unwrap_err();
    assert!(error.contains("package not found"), "{error}");
    assert!(downloader.urls().is_empty());
}

// MARK: - Confinement of package files

#[test]
fn a_package_cannot_read_outside_its_own_folder_through_dot_dot() {
    let setup = Setup::new();
    let dir = add_package(setup.cache.path(), "preview", "demo", "1.0.0");
    fs::write(dir.join("lib.typ"), "#let leak = read(\"../../../../secret.txt\")").unwrap();
    setup.project.write("secret.txt", "project secret");
    let main = "#import \"@preview/demo:1.0.0\": leak\n#leak";
    let error = compile(&setup.world(setup.packages(false, &RecordingDownloader::default()), main)).unwrap_err();
    assert!(error.contains("escape the project root") || error.contains("escape"), "{error}");
}

#[test]
fn a_symlink_inside_a_package_cannot_reach_a_file_outside_it() {
    let setup = Setup::new();
    let dir = add_package(setup.cache.path(), "preview", "demo", "1.0.0");
    let secret = setup.project.path().join("secret.txt");
    fs::write(&secret, "project secret").unwrap();
    symlink(&secret, dir.join("evil.txt")).unwrap();
    fs::write(dir.join("lib.typ"), "#let leak = read(\"evil.txt\")").unwrap();
    let main = "#import \"@preview/demo:1.0.0\": leak\n#leak";
    let error = compile(&setup.world(setup.packages(false, &RecordingDownloader::default()), main)).unwrap_err();
    assert!(error.contains("access denied"), "{error}");
}

#[test]
fn a_package_file_starting_with_a_slash_is_relative_to_the_package_not_the_project() {
    let setup = Setup::new();
    let dir = add_package(setup.cache.path(), "preview", "demo", "1.0.0");
    fs::write(dir.join("data.txt"), "from the package").unwrap();
    fs::write(dir.join("lib.typ"), "#let value = read(\"/data.txt\")").unwrap();
    setup.project.write("data.txt", "from the project");
    let main = "#import \"@preview/demo:1.0.0\": value\n#assert(value == \"from the package\")";
    let world = setup.world(setup.packages(false, &RecordingDownloader::default()), main);
    assert_eq!(compile(&world), Ok(1));
}

// MARK: - The real network (run on purpose: `cargo test -- --ignored`)

/// Downloads `@preview/oxifmt:0.2.1` (about 12 KB) from packages.typst.org into a throw-away
/// cache, compiles with it, then compiles again with the network off.
#[test]
#[ignore = "makes a real network request"]
fn a_real_download_lands_in_the_cache_and_then_works_offline() {
    let setup = Setup::new();
    let main = "#import \"@preview/oxifmt:0.2.1\": strfmt\n#assert(strfmt(\"{} + {}\", 2, 3) == \"2 + 3\")";
    let online = Arc::new(Packages::new(PackagesConfig {
        cache_dir: setup.cache.path().to_path_buf(),
        local_dir: None,
        allow_network: true,
    }));
    assert_eq!(compile(&setup.world(online, main)), Ok(1));
    assert!(setup.cache.path().join("preview/oxifmt/0.2.1/typst.toml").is_file());

    let offline = Arc::new(Packages::new(PackagesConfig {
        cache_dir: setup.cache.path().to_path_buf(),
        local_dir: None,
        allow_network: false,
    }));
    assert_eq!(compile(&setup.world(offline, main)), Ok(1));
}
