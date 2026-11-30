//! Syntax highlighting from Typst's own parser, with no `World` and no compilation.
//!
//! The editor colors text with the same grammar the compiler reads, so the two never
//! disagree about what a `#` or a `$` starts. A span covers a run of bytes with one
//! [`HighlightTag`]; text with no tag (plain words, spaces) has no span. Positions are
//! byte offsets into the UTF-8 text, as in diagnostics; Swift converts them (T2.9).
//!
//! The tag names are part of the interface (see [`HighlightTag::name`]): they are what the
//! editor's theme is keyed on.

use std::ops::Range;

use typst::syntax::{highlight as tag_of, parse, LinkedNode, Tag};

use crate::json::Json;

/// What kind of thing a run of text is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum HighlightTag {
    Comment,
    Punctuation,
    Escape,
    Strong,
    Emph,
    Link,
    Raw,
    Label,
    Ref,
    Heading,
    ListMarker,
    ListTerm,
    MathDelimiter,
    MathOperator,
    MathGroupingParens,
    Keyword,
    Operator,
    Number,
    String,
    Function,
    Interpolated,
    Error,
}

impl HighlightTag {
    /// The stable name used in JSON and in the editor's theme.
    pub fn name(self) -> &'static str {
        match self {
            HighlightTag::Comment => "comment",
            HighlightTag::Punctuation => "punctuation",
            HighlightTag::Escape => "escape",
            HighlightTag::Strong => "strong",
            HighlightTag::Emph => "emph",
            HighlightTag::Link => "link",
            HighlightTag::Raw => "raw",
            HighlightTag::Label => "label",
            HighlightTag::Ref => "ref",
            HighlightTag::Heading => "heading",
            HighlightTag::ListMarker => "list_marker",
            HighlightTag::ListTerm => "list_term",
            HighlightTag::MathDelimiter => "math_delimiter",
            HighlightTag::MathOperator => "math_operator",
            HighlightTag::MathGroupingParens => "math_grouping_parens",
            HighlightTag::Keyword => "keyword",
            HighlightTag::Operator => "operator",
            HighlightTag::Number => "number",
            HighlightTag::String => "string",
            HighlightTag::Function => "function",
            HighlightTag::Interpolated => "interpolated",
            HighlightTag::Error => "error",
        }
    }
}

// Exhaustive on purpose: a tag added by a Typst upgrade must stop the build here, so it
// is given a name deliberately instead of being dropped.
impl From<Tag> for HighlightTag {
    fn from(tag: Tag) -> Self {
        match tag {
            Tag::Comment => HighlightTag::Comment,
            Tag::Punctuation => HighlightTag::Punctuation,
            Tag::Escape => HighlightTag::Escape,
            Tag::Strong => HighlightTag::Strong,
            Tag::Emph => HighlightTag::Emph,
            Tag::Link => HighlightTag::Link,
            Tag::Raw => HighlightTag::Raw,
            Tag::Label => HighlightTag::Label,
            Tag::Ref => HighlightTag::Ref,
            Tag::Heading => HighlightTag::Heading,
            Tag::ListMarker => HighlightTag::ListMarker,
            Tag::ListTerm => HighlightTag::ListTerm,
            Tag::MathDelimiter => HighlightTag::MathDelimiter,
            Tag::MathOperator => HighlightTag::MathOperator,
            Tag::MathGroupingParens => HighlightTag::MathGroupingParens,
            Tag::Keyword => HighlightTag::Keyword,
            Tag::Operator => HighlightTag::Operator,
            Tag::Number => HighlightTag::Number,
            Tag::String => HighlightTag::String,
            Tag::Function => HighlightTag::Function,
            Tag::Interpolated => HighlightTag::Interpolated,
            Tag::Error => HighlightTag::Error,
        }
    }
}

/// A run of bytes `start..end` (end exclusive) of one tag.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HighlightSpan {
    pub start: usize,
    pub end: usize,
    pub tag: HighlightTag,
}

/// The spans of the whole text, in order, never overlapping. Neighbors with the same tag
/// are one span, so a `// comment` is one span, not one per word.
pub fn highlight(text: &str) -> Vec<HighlightSpan> {
    highlight_range(text, 0..text.len())
}

/// The spans that fall in `range`, cut to it. The text is parsed whole (a tag depends on
/// what surrounds it), but only the part asked for is returned, so an editor can color
/// just what changed. `range` is clamped to the text; on a byte that is not a character
/// boundary the cut is exactly there, so extend it to whole lines first.
pub fn highlight_range(text: &str, range: Range<usize>) -> Vec<HighlightSpan> {
    let range = range.start.min(text.len())..range.end.min(text.len());
    if range.start >= range.end {
        return Vec::new();
    }
    let root = parse(text);
    let mut spans = Vec::new();
    walk(&LinkedNode::new(&root), None, &range, &mut spans);
    spans
}

/// A leaf takes its own tag, or else the nearest enclosing node's: the words of a heading
/// are headings, the body of a `*strong*` is strong.
fn walk(node: &LinkedNode, inherited: Option<HighlightTag>, range: &Range<usize>, out: &mut Vec<HighlightSpan>) {
    let node_range = node.range();
    if node_range.end <= range.start || node_range.start >= range.end {
        return;
    }
    let tag = tag_of(node).map(HighlightTag::from).or(inherited);
    let mut children = node.children().peekable();
    if children.peek().is_none() {
        if let Some(tag) = tag {
            push(out, node_range.start.max(range.start), node_range.end.min(range.end), tag);
        }
        return;
    }
    for child in children {
        walk(&child, tag, range, out);
    }
}

fn push(out: &mut Vec<HighlightSpan>, start: usize, end: usize, tag: HighlightTag) {
    if start >= end {
        return;
    }
    if let Some(last) = out.last_mut() {
        if last.tag == tag && last.end == start {
            last.end = end;
            return;
        }
    }
    out.push(HighlightSpan { start, end, tag });
}

/// The spans as JSON: `{"version": 1, "spans": [{"start": 0, "end": 7, "tag": "heading"}]}`.
pub fn to_json(spans: &[HighlightSpan], pretty: bool) -> String {
    let items = spans
        .iter()
        .map(|s| {
            Json::Object(vec![
                ("start", Json::Number(s.start)),
                ("end", Json::Number(s.end)),
                ("tag", Json::Str(s.tag.name().to_string())),
            ])
        })
        .collect();
    Json::Object(vec![("version", Json::Number(1)), ("spans", Json::Array(items))]).render(pretty)
}
