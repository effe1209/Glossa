//! Completions while typing: what `typst-ide` offers at a cursor.
//!
//! It works on the world's current text of the file (the unsaved text set with `set_overlay`) and,
//! when there is one, on the last good preview, which adds label completions. Positions are byte
//! offsets in the file's UTF-8 text, as everywhere else in this crate.
//!
//! [`complete`] answers `from`, the byte offset where the text to replace begins (the end of the
//! replacement is the cursor), and the options that match what was typed since `from`.

use typst::World;
use typst_ide::{Completion, CompletionKind};
use typst_layout::PagedDocument;

use crate::json::Json;
use crate::GlossaWorld;

/// More than this is never useful in a popup and only costs time to carry across.
const MAX_ITEMS: usize = 300;

/// The options at byte `offset` of project file `file`, or `None` when there is nothing to offer
/// (the cursor is not at something completable, past the end or inside a multi-byte character,
/// or the file is not one the world can read). `explicit` is a completion asked for with a key
/// instead of one that came from typing.
pub fn complete(
    world: &GlossaWorld,
    document: Option<&PagedDocument>,
    file: &str,
    offset: usize,
    explicit: bool,
) -> Option<(usize, Vec<Completion>)> {
    let id = world.file_id(file).ok()?;
    let source = world.source(id).ok()?;
    let text = source.text();
    if offset > text.len() || !text.is_char_boundary(offset) {
        return None;
    }
    let (from, items) = typst_ide::autocomplete(world, document, &source, offset, explicit)?;
    let typed = text.get(from..offset).unwrap_or("");
    Some((from, narrow(items, typed)))
}

/// `typst-ide` offers everything that fits the place and leaves the narrowing to the editor. Here only
/// what matches the text typed so far is kept, case-insensitively: labels that begin with it first, then
/// those that contain it, each group in `typst-ide`'s order. Nothing typed keeps everything.
fn narrow(items: Vec<Completion>, typed: &str) -> Vec<Completion> {
    if typed.is_empty() {
        let mut items = items;
        items.truncate(MAX_ITEMS);
        return items;
    }
    let needle = typed.to_lowercase();
    let (mut starts, mut contains) = (Vec::new(), Vec::new());
    for item in items {
        let label = item.label.to_lowercase();
        if label.starts_with(&needle) {
            starts.push(item);
        } else if label.contains(&needle) {
            contains.push(item);
        }
    }
    starts.append(&mut contains);
    starts.truncate(MAX_ITEMS);
    starts
}

fn kind_name(kind: &CompletionKind) -> &'static str {
    match kind {
        CompletionKind::Syntax => "syntax",
        CompletionKind::Func => "func",
        CompletionKind::Type => "type",
        CompletionKind::Param => "param",
        CompletionKind::Constant => "constant",
        CompletionKind::Path => "path",
        CompletionKind::Package => "package",
        CompletionKind::Label => "label",
        CompletionKind::Font => "font",
        CompletionKind::Symbol(_) => "symbol",
    }
}

/// A reply as JSON: `{"version": 1, "completions": null}` for nothing, otherwise
/// `{"version": 1, "completions": {"from": N, "items": [{"kind", "label", "apply", "detail",
/// "symbol"}]}}` with `apply`, `detail` and `symbol` `null` when absent.
pub fn to_json(result: Option<&(usize, Vec<Completion>)>, pretty: bool) -> String {
    let value = match result {
        None => Json::Null,
        Some((from, items)) => {
            let items = items
                .iter()
                .map(|c| {
                    let symbol = match &c.kind {
                        CompletionKind::Symbol(s) => Json::Str(s.to_string()),
                        _ => Json::Null,
                    };
                    Json::Object(vec![
                        ("kind", Json::Str(kind_name(&c.kind).into())),
                        ("label", Json::Str(c.label.to_string())),
                        ("apply", c.apply.as_ref().map_or(Json::Null, |a| Json::Str(a.to_string()))),
                        ("detail", c.detail.as_ref().map_or(Json::Null, |d| Json::Str(d.to_string()))),
                        ("symbol", symbol),
                    ])
                })
                .collect();
            Json::Object(vec![("from", Json::Number(*from)), ("items", Json::Array(items))])
        }
    };
    Json::Object(vec![("version", Json::Number(1)), ("completions", value)]).render(pretty)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(label: &str) -> Completion {
        Completion { kind: CompletionKind::Func, label: label.into(), apply: None, detail: None }
    }

    fn names(items: &[Completion]) -> Vec<String> {
        items.iter().map(|c| c.label.to_string()).collect()
    }

    #[test]
    fn labels_that_begin_with_the_text_come_first_each_group_in_order() {
        let items = vec![item("outline"), item("line"), item("lineno"), item("Linear"), item("circle")];
        assert_eq!(names(&narrow(items, "LIN")), ["line", "lineno", "Linear", "outline"]);
    }

    #[test]
    fn nothing_typed_keeps_everything_up_to_the_cap() {
        let items: Vec<Completion> = (0..MAX_ITEMS + 50).map(|i| item(&format!("f{i}"))).collect();
        assert_eq!(narrow(items.clone(), "").len(), MAX_ITEMS);
        assert_eq!(narrow(items, "f").len(), MAX_ITEMS, "a typed text is capped too");
    }

    #[test]
    fn nothing_matching_leaves_nothing() {
        assert!(narrow(vec![item("a"), item("b")], "zz").is_empty());
    }
}
