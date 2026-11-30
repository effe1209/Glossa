//! Where packages come from, and whether they may be downloaded.
//!
//! Typst's own tooling looks in the user's system folders (`~/Library/Caches/typst`
//! and `~/Library/Application Support/typst`). Glossa does not: inside the sandbox those
//! are out of reach, and a cache shared with another Typst version is a bad neighbor
//! (ADR-T07). Every folder here is given explicitly by the app instead:
//!
//! - `local_dir`: packages the user keeps (`<dir>/local/<name>/<version>`, any namespace
//!   other than `preview` too). Never downloaded into, never written.
//! - `cache_dir`: downloaded `@preview` packages (`<dir>/preview/<name>/<version>`).
//!
//! Lookup order is `local_dir`, then `cache_dir`, then, only for `@preview` and only if
//! the network is allowed, a download from `https://packages.typst.org`. A package in the
//! cache never touches the network. With the network off, a missing `@preview` package
//! is reported as such (see [`OFFLINE_MESSAGE`]) rather than as "not found".

use std::path::PathBuf;

use typst::diag::PackageError;
use typst::syntax::package::PackageSpec;
use typst_kit::downloader::{Downloader, SystemDownloader};
use typst_kit::packages::{FsPackages, UniversePackages};

/// The reason carried by the error for a `@preview` package that is not in the cache
/// while the network is off. Diagnostics tell it apart from a package that does not exist.
pub const OFFLINE_MESSAGE: &str = "offline mode: the package is not in the cache and downloads are off";

#[derive(Debug, Clone)]
pub struct PackagesConfig {
    /// Where downloaded `@preview` packages are kept. Created on the first download.
    pub cache_dir: PathBuf,
    /// The user's own packages, if the app has one. Read only.
    pub local_dir: Option<PathBuf>,
    /// Whether a missing `@preview` package may be downloaded.
    pub allow_network: bool,
}

pub struct Packages {
    cache: FsPackages,
    local: Option<FsPackages>,
    /// `None` when the network is off: nothing can then reach it.
    registry: Option<UniversePackages>,
}

impl Packages {
    /// Packages that download over HTTPS, with the system TLS, when allowed.
    pub fn new(config: PackagesConfig) -> Self {
        let user_agent = concat!("glossa-typst-core/", env!("CARGO_PKG_VERSION"));
        Self::with_downloader(config, SystemDownloader::new(user_agent))
    }

    /// Like [`new`](Self::new) with another way to download: a host that wants to show
    /// progress, and the tests.
    pub fn with_downloader(config: PackagesConfig, downloader: impl Downloader) -> Self {
        Self {
            cache: FsPackages::new(config.cache_dir),
            local: config.local_dir.map(FsPackages::new),
            registry: config.allow_network.then(|| UniversePackages::new(downloader)),
        }
    }

    /// The registry downloads come from, or `None` when the network is off.
    pub fn registry_url(&self) -> Option<&str> {
        self.registry.as_ref().map(UniversePackages::url)
    }

    /// The folder holding `spec`'s files, fetching the package first if it is a `@preview`
    /// one that is missing and the network is allowed. The folder is not canonicalized or
    /// confined here: the world does both when it reads from it.
    pub fn obtain(&self, spec: &PackageSpec) -> Result<PathBuf, PackageError> {
        if let Some(root) = self.local.as_ref().and_then(|local| local.obtain(spec)) {
            return Ok(root.path().to_path_buf());
        }
        if let Some(root) = self.cache.obtain(spec) {
            return Ok(root.path().to_path_buf());
        }
        if spec.namespace != UniversePackages::NAMESPACE {
            return Err(PackageError::NotFound(spec.clone()));
        }
        let Some(registry) = &self.registry else {
            return Err(PackageError::NetworkFailed(Some(OFFLINE_MESSAGE.into())));
        };
        let mut archive = registry.package(spec)?;
        self.cache.store(spec, |dir| {
            archive
                .unpack(dir)
                .map_err(|e| PackageError::MalformedArchive(Some(format!("{e}").into())))
        })?;
        self.cache
            .obtain(spec)
            .map(|root| root.path().to_path_buf())
            .ok_or_else(|| PackageError::NotFound(spec.clone()))
    }
}
