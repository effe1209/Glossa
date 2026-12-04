//! Glossa's in-process Typst compiler.
//!
//! This crate is the single place Glossa talks to Typst. The C ABI (`gt_*`), fonts,
//! packages, diagnostics, highlighting and jump-to-source are added by the M2 tasks;
//! see `docs/typst/M0-spike.md` for the decisions behind them.

pub mod autocomplete;
pub mod diagnostics;
pub mod export;
pub mod ffi;
pub mod fonts;
pub mod highlight;
pub mod jump;
mod json;
pub mod packages;
pub mod world;

pub use fonts::{Fonts, FontsBuilder};
pub use packages::{Packages, PackagesConfig};
pub use world::{GlossaWorld, WorldError};
