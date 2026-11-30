//! Overlay and root-confinement behavior of `GlossaWorld`, through real compilations.

use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use glossa_typst_core::{GlossaWorld, WorldError};
use typst::diag::FileError;
use typst::World;
use typst_layout::PagedDocument;

/// A 1x1 PNG, so a test can `#image` something without a fixture file.
const PNG: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xde, 0x00, 0x00, 0x00, 0x0c, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0x38, 0x21, 0x27, 0x07, 0x00, 0x02, 0xb6, 0x01, 0x05, 0x34, 0xa6, 0x75, 0xaa, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82];

/// A temporary directory that is removed when dropped. Everything a test writes lives here.
struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-core-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&path).unwrap();
        // Canonical, so comparisons with the world's own canonical root hold on macOS (/var -> /private/var).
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

/// A project folder `<tmp>/project` next to a file the project must never reach, `<tmp>/secret.txt`.
fn project_with_secret() -> (TempDir, PathBuf) {
    let tmp = TempDir::new();
    tmp.write("secret.txt", "TOP SECRET");
    let project = tmp.path().join("project");
    fs::create_dir_all(&project).unwrap();
    (tmp, project)
}

/// The number of pages, or the error messages.
fn compile(world: &GlossaWorld) -> Result<usize, Vec<String>> {
    match typst::compile::<PagedDocument>(world).output {
        Ok(doc) => Ok(doc.pages().len()),
        Err(errors) => Err(errors.iter().map(|e| e.message.to_string()).collect()),
    }
}

fn errors_of(world: &GlossaWorld) -> String {
    compile(world).expect_err("compilation should have failed").join(" | ")
}

// MARK: - Reading the project

#[test]
fn compiles_a_project_with_includes_and_images() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "= Title\n#include \"chapters/intro.typ\"\n#image(\"assets/dot.png\", width: 1cm)\n");
    tmp.write("chapters/intro.typ", "Included from a subfolder.");
    tmp.write("assets/dot.png", PNG);
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    assert_eq!(compile(&world), Ok(1));
}

#[test]
fn a_leading_slash_means_the_project_root_not_the_file_system_root() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "#assert(read(\"/data/value.txt\") == \"from the project\")");
    tmp.write("data/value.txt", "from the project");
    assert_eq!(compile(&GlossaWorld::new(tmp.path(), "main.typ").unwrap()), Ok(1));

    // /etc/hosts exists on the machine but there is no <root>/etc/hosts: not found, nothing leaked.
    tmp.write("main.typ", "#read(\"/etc/hosts\")");
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    assert!(errors_of(&world).contains("not found"), "{}", errors_of(&world));
}

#[test]
fn a_missing_root_is_an_error() {
    let tmp = TempDir::new();
    let missing = tmp.path().join("no-such-folder");
    assert!(matches!(GlossaWorld::new(&missing, "main.typ"), Err(WorldError::Root { .. })));
}

#[test]
fn a_directory_and_a_non_utf8_source_are_reported_as_such() {
    let tmp = TempDir::new();
    fs::create_dir_all(tmp.path().join("folder")).unwrap();
    tmp.write("binary.typ", [0xff, 0xfe, 0x00]);
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    let folder = world.file_id("folder").unwrap();
    let binary = world.file_id("binary.typ").unwrap();
    assert!(matches!(world.file(folder), Err(FileError::IsDirectory)));
    assert!(matches!(world.source(binary), Err(FileError::InvalidUtf8)));
}

// MARK: - Root confinement

#[test]
fn dot_dot_cannot_leave_the_root() {
    let (_tmp, project) = project_with_secret();
    fs::write(project.join("main.typ"), "#read(\"../secret.txt\")").unwrap();
    let world = GlossaWorld::new(&project, "main.typ").unwrap();
    assert!(errors_of(&world).contains("escape the project root"), "{}", errors_of(&world));
}

#[test]
fn a_symlink_to_a_file_outside_the_root_is_refused() {
    let (tmp, project) = project_with_secret();
    symlink(tmp.path().join("secret.txt"), project.join("link.txt")).unwrap();
    fs::write(project.join("main.typ"), "#read(\"link.txt\")").unwrap();
    let world = GlossaWorld::new(&project, "main.typ").unwrap();
    assert!(errors_of(&world).contains("access denied"), "{}", errors_of(&world));
    assert!(matches!(world.file(world.file_id("link.txt").unwrap()), Err(FileError::AccessDenied)));
}

#[test]
fn a_symlinked_folder_pointing_outside_the_root_is_refused() {
    let (tmp, project) = project_with_secret();
    symlink(tmp.path(), project.join("out")).unwrap();
    let world = GlossaWorld::new(&project, "main.typ").unwrap();
    assert!(matches!(world.file(world.file_id("out/secret.txt").unwrap()), Err(FileError::AccessDenied)));
}

#[test]
fn a_symlink_that_stays_inside_the_root_works() {
    let (_tmp, project) = project_with_secret();
    fs::write(project.join("real.txt"), "inside").unwrap();
    symlink(project.join("real.txt"), project.join("alias.txt")).unwrap();
    fs::write(project.join("main.typ"), "#assert(read(\"alias.txt\") == \"inside\")").unwrap();
    assert_eq!(compile(&GlossaWorld::new(&project, "main.typ").unwrap()), Ok(1));
}

#[test]
fn a_root_given_through_a_symlink_still_confines_reads() {
    let (tmp, project) = project_with_secret();
    let via_link = tmp.path().join("project-link");
    symlink(&project, &via_link).unwrap();
    fs::write(project.join("main.typ"), "= ok").unwrap();
    symlink(tmp.path().join("secret.txt"), project.join("link.txt")).unwrap();
    let world = GlossaWorld::new(&via_link, "main.typ").unwrap();
    assert_eq!(compile(&world), Ok(1));
    assert!(matches!(world.file(world.file_id("link.txt").unwrap()), Err(FileError::AccessDenied)));
}

#[test]
fn a_package_is_not_found_until_packages_are_supported() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "#import \"@preview/oxifmt:0.2.1\": strfmt");
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    assert!(errors_of(&world).contains("package not found"), "{}", errors_of(&world));
}

#[test]
fn paths_that_are_not_project_paths_are_rejected_when_given_to_the_world() {
    let tmp = TempDir::new();
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    for bad in ["../outside.typ", "a/../../outside.typ", "dir\\file.typ"] {
        assert!(matches!(world.set_overlay(bad, "x"), Err(WorldError::InvalidPath { .. })), "{bad}");
        assert!(matches!(world.file_id(bad), Err(WorldError::InvalidPath { .. })), "{bad}");
    }
    assert!(!world.has_overlay("../outside.typ"));
}

// MARK: - Overlays

#[test]
fn an_overlay_is_compiled_without_a_file_on_disk() {
    let tmp = TempDir::new();
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    assert!(errors_of(&world).contains("not found"));

    world.set_overlay("main.typ", "= Only in memory").unwrap();
    assert_eq!(compile(&world), Ok(1));
    assert!(!tmp.path().join("main.typ").exists(), "an overlay must never be written to disk");
}

#[test]
fn an_overlay_wins_over_the_disk_and_removing_it_restores_the_disk() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "#assert(read(\"data.txt\") == \"disk\")");
    tmp.write("data.txt", "disk");
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    assert_eq!(compile(&world), Ok(1));

    world.set_overlay("data.txt", "overlay").unwrap();
    assert!(world.has_overlay("data.txt"));
    assert!(compile(&world).is_err(), "main still expects the disk contents");

    tmp.write("main.typ", "#assert(read(\"data.txt\") == \"overlay\")");
    world.invalidate(&["main.typ"]);
    assert_eq!(compile(&world), Ok(1));

    world.remove_overlay("data.txt").unwrap();
    assert!(!world.has_overlay("data.txt"));
    assert!(compile(&world).is_err(), "disk contents are back, and main expects the overlay");
}

#[test]
fn an_overlay_can_add_a_file_that_does_not_exist_on_disk() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "#include \"new.typ\"");
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    assert!(compile(&world).is_err());
    world.set_overlay("new.typ", "A file that exists only in the editor.").unwrap();
    assert_eq!(compile(&world), Ok(1));
}

#[test]
fn editing_an_overlay_again_is_seen_by_the_next_compilation() {
    let tmp = TempDir::new();
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    world.set_overlay("main.typ", "= One page").unwrap();
    assert_eq!(compile(&world), Ok(1));
    world.set_overlay("main.typ", "= Two pages\n#pagebreak()\nSecond").unwrap();
    assert_eq!(compile(&world), Ok(2));
    world.set_overlay("main.typ", "= One again").unwrap();
    assert_eq!(compile(&world), Ok(1));
}

#[test]
fn an_overlay_survives_invalidation_of_its_path() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "= disk");
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    world.set_overlay("main.typ", "= overlay").unwrap();
    world.invalidate(&["main.typ"]);
    let id = world.file_id("main.typ").unwrap();
    assert_eq!(world.source(id).unwrap().text(), "= overlay");
}

// MARK: - Invalidation and the main file

#[test]
fn a_file_changed_on_disk_is_read_again_only_after_invalidate() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "= first");
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    let id = world.file_id("main.typ").unwrap();
    assert_eq!(world.source(id).unwrap().text(), "= first");

    tmp.write("main.typ", "= second");
    assert_eq!(world.source(id).unwrap().text(), "= first", "cached until told otherwise");
    world.invalidate(&["main.typ", "../not-a-project-path"]);
    assert_eq!(world.source(id).unwrap().text(), "= second");
}

#[test]
fn invalidate_also_refreshes_raw_files() {
    let tmp = TempDir::new();
    tmp.write("data.bin", [1u8, 2, 3]);
    let world = GlossaWorld::new(tmp.path(), "main.typ").unwrap();
    let id = world.file_id("data.bin").unwrap();
    assert_eq!(world.file(id).unwrap().as_slice(), &[1, 2, 3]);
    tmp.write("data.bin", [9u8]);
    world.invalidate(&["data.bin"]);
    assert_eq!(world.file(id).unwrap().as_slice(), &[9]);
}

#[test]
fn the_main_file_can_be_changed() {
    let tmp = TempDir::new();
    tmp.write("a.typ", "= A");
    tmp.write("b.typ", "= B\n#pagebreak()\nSecond page");
    let mut world = GlossaWorld::new(tmp.path(), "a.typ").unwrap();
    assert_eq!(compile(&world), Ok(1));
    world.set_main("b.typ").unwrap();
    assert_eq!(compile(&world), Ok(2));
    assert!(matches!(world.set_main("../b.typ"), Err(WorldError::InvalidPath { .. })));
}

#[test]
fn the_date_is_a_plausible_calendar_date() {
    let tmp = TempDir::new();
    tmp.write("main.typ", "#assert(datetime.today().year() >= 2026)");
    assert_eq!(compile(&GlossaWorld::new(tmp.path(), "main.typ").unwrap()), Ok(1));
}
