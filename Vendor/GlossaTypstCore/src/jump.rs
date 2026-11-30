//! Going between the source and the preview.
//!
//! Both directions work on the compiled [`PagedDocument`] and need the world that produced
//! it, because a click is resolved through the spans the layout kept.
//!
//! - [`from_click`]: a point on a page of the preview to the place in the source (or the
//!   address of a link) it came from.
//! - [`from_cursor`]: a byte offset in a source file to where that text landed in the
//!   preview.
//!
//! The match is by line of text, not by word: Typst merges the plain text of a line into one
//! element, so a click leads to where that run began, and a cursor in the middle of a line
//! leads to the start of the line's run. That is enough to scroll to the right place.
//!
//! Page numbers start at 1. Coordinates are in points (1/72 inch) from the top-left corner
//! of the page, as in the PDF the preview shows. Source positions are byte offsets in the
//! file's UTF-8 text, as everywhere else in this crate.

use std::num::NonZeroUsize;

use typst::introspection::PagedPosition;
use typst::layout::{Abs, Point};
use typst::World;
use typst_ide::{Jump, IdeWorld};
use typst_layout::PagedDocument;

use crate::diagnostics::file_ref;
use crate::json::Json;
use crate::GlossaWorld;

impl IdeWorld for GlossaWorld {
    fn upcast(&self) -> &dyn World {
        self
    }
}

/// Where a click in the preview leads.
#[derive(Debug, Clone, PartialEq)]
pub enum JumpTarget {
    /// A place in a source file. `package` is `Some` for a file inside a package.
    Source { file: String, package: Option<String>, offset: usize },
    /// A link to open.
    Url(String),
    /// Another place in the preview (a link inside the document).
    Page { page: usize, x: f64, y: f64 },
}

/// A place in the preview.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PagePosition {
    pub page: usize,
    pub x: f64,
    pub y: f64,
}

impl From<PagedPosition> for PagePosition {
    fn from(p: PagedPosition) -> Self {
        PagePosition { page: p.page.get(), x: p.point.x.to_pt(), y: p.point.y.to_pt() }
    }
}

/// What the click at (`x`, `y`) on `page` points to, if anything: a click on a margin, or
/// on a page that does not exist, or at a coordinate that is not a number, leads nowhere.
pub fn from_click(world: &GlossaWorld, document: &PagedDocument, page: usize, x: f64, y: f64) -> Option<JumpTarget> {
    if !x.is_finite() || !y.is_finite() || page == 0 || page > document.pages().len() {
        return None;
    }
    let position = PagedPosition { page: NonZeroUsize::new(page)?, point: Point::new(Abs::pt(x), Abs::pt(y)) };
    match typst_ide::jump_from_click(world, document, &position)? {
        Jump::File(id, offset) => {
            let (file, package) = file_ref(id);
            Some(JumpTarget::Source { file, package, offset })
        }
        Jump::Url(url) => Some(JumpTarget::Url(url.as_str().to_string())),
        Jump::Position(p) => {
            let p = PagePosition::from(p);
            Some(JumpTarget::Page { page: p.page, x: p.x, y: p.y })
        }
    }
}

/// Where the text at byte `offset` of project file `file` landed in the preview. Empty when
/// the offset is not a place the layout kept (whitespace, a comment, code that produced no
/// text), when it is past the end or inside a multi-byte character, or when the file is
/// not one the world can read. More than one place is possible: the text can appear again.
pub fn from_cursor(world: &GlossaWorld, document: &PagedDocument, file: &str, offset: usize) -> Vec<PagePosition> {
    let Ok(id) = world.file_id(file) else { return Vec::new() };
    let Ok(source) = world.source(id) else { return Vec::new() };
    let text = source.text();
    if offset > text.len() || !text.is_char_boundary(offset) {
        return Vec::new();
    }
    typst_ide::jump_from_cursor(document, &source, offset).into_iter().map(PagePosition::from).collect()
}

/// A jump result as JSON, `{"version": 1, "target": ...}` with `target` one of
/// `null` (nowhere), `{"kind": "source", "file", "package", "offset"}`,
/// `{"kind": "url", "url"}` or `{"kind": "page", "page", "x", "y"}`.
pub fn target_to_json(target: Option<&JumpTarget>, pretty: bool) -> String {
    let value = match target {
        None => Json::Null,
        Some(JumpTarget::Source { file, package, offset }) => Json::Object(vec![
            ("kind", Json::Str("source".into())),
            ("file", Json::Str(file.clone())),
            ("package", package.clone().map_or(Json::Null, Json::Str)),
            ("offset", Json::Number(*offset)),
        ]),
        Some(JumpTarget::Url(url)) => {
            Json::Object(vec![("kind", Json::Str("url".into())), ("url", Json::Str(url.clone()))])
        }
        Some(JumpTarget::Page { page, x, y }) => Json::Object(vec![
            ("kind", Json::Str("page".into())),
            ("page", Json::Number(*page)),
            ("x", Json::Float(*x)),
            ("y", Json::Float(*y)),
        ]),
    };
    Json::Object(vec![("version", Json::Number(1)), ("target", value)]).render(pretty)
}

/// Places in the preview as JSON: `{"version": 1, "positions": [{"page", "x", "y"}]}`.
pub fn positions_to_json(positions: &[PagePosition], pretty: bool) -> String {
    let items = positions
        .iter()
        .map(|p| Json::Object(vec![("page", Json::Number(p.page)), ("x", Json::Float(p.x)), ("y", Json::Float(p.y))]))
        .collect();
    Json::Object(vec![("version", Json::Number(1)), ("positions", Json::Array(items))]).render(pretty)
}
