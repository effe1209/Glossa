//! Syntax highlighting: the tags, the byte offsets, and the invariants that must hold for
//! any text, including text that is not valid Typst.

use glossa_typst_core::highlight::{highlight, highlight_range, to_json, HighlightSpan, HighlightTag};

/// Each span as (the text it covers, its tag name).
fn spans_of(text: &str) -> Vec<(&str, &'static str)> {
    highlight(text).into_iter().map(|s| (&text[s.start..s.end], s.tag.name())).collect()
}

fn assert_well_formed(text: &str, spans: &[HighlightSpan]) {
    let mut previous_end = 0;
    for s in spans {
        assert!(s.start < s.end, "empty span {s:?} in {text:?}");
        assert!(s.start >= previous_end, "overlap or disorder at {s:?} in {text:?}");
        assert!(s.end <= text.len(), "past the end: {s:?} in {text:?}");
        assert!(
            text.is_char_boundary(s.start) && text.is_char_boundary(s.end),
            "{s:?} cuts a character of {text:?}"
        );
        previous_end = s.end;
    }
}

// MARK: - What gets which tag

#[test]
fn markup_code_math_and_references_get_their_tags() {
    let text = "= Title\n*bold* _it_ #let x = 1 + 2 // note\n#f(\"s\", a: 3) $x^2$ @ref <lbl> `raw` https://a.b";
    assert_eq!(
        spans_of(text),
        [
            ("= Title", "heading"),
            ("*bold*", "strong"),
            ("_it_", "emph"),
            ("#let", "keyword"),
            ("=", "operator"),
            ("1", "number"),
            ("+", "operator"),
            ("2", "number"),
            ("// note", "comment"),
            ("#f", "function"),
            ("(", "punctuation"),
            ("\"s\"", "string"),
            (",", "punctuation"),
            (":", "punctuation"),
            ("3", "number"),
            (")", "punctuation"),
            ("$", "math_delimiter"),
            ("^", "math_operator"),
            ("$", "math_delimiter"),
            ("@ref", "ref"),
            ("<lbl>", "label"),
            ("`raw`", "raw"),
            ("https://a.b", "link"),
        ]
    );
}

#[test]
fn list_markers_and_terms() {
    assert_eq!(
        spans_of("- item\n+ num\n/ Term: desc"),
        [("-", "list_marker"), ("+", "list_marker"), ("/", "list_marker"), ("Term", "list_term"), (":", "punctuation")]
    );
}

#[test]
fn a_long_comment_is_one_span_not_one_per_word() {
    assert_eq!(spans_of("// a b c d e"), [("// a b c d e", "comment")]);
}

#[test]
fn text_that_is_not_valid_is_marked_as_an_error() {
    assert!(spans_of("#let x = \"open").contains(&("\"open", "error")));
    assert!(spans_of("#)").contains(&(")", "error")));
}

#[test]
fn plain_words_have_no_span_and_an_empty_text_has_none_at_all() {
    assert!(highlight("").is_empty());
    assert!(highlight("just some words\n\nand more").is_empty());
}

// MARK: - Bytes, not characters

#[test]
fn offsets_are_bytes_after_accents_and_emoji() {
    let text = "é😀 *é* #let x = 1";
    let spans = highlight(text);
    let strong = spans.iter().find(|s| s.tag == HighlightTag::Strong).unwrap();
    // é is 2 bytes, 😀 is 4, the space is 1: the star is at byte 7, not at character 3.
    assert_eq!((strong.start, strong.end), (7, 11));
    assert_eq!(&text[strong.start..strong.end], "*é*");
    let keyword = spans.iter().find(|s| s.tag == HighlightTag::Keyword).unwrap();
    assert_eq!(&text[keyword.start..keyword.end], "#let");
    assert!(keyword.start > text.chars().take_while(|&c| c != '#').count());
}

#[test]
fn crlf_line_endings_do_not_shift_anything() {
    let text = "= One\r\n*two*\r\n#let a = 3\r\n";
    assert_eq!(spans_of(text), [("= One", "heading"), ("*two*", "strong"), ("#let", "keyword"), ("=", "operator"), ("3", "number")]);
}

// MARK: - Invariants for any text

const SAMPLES: &[&str] = &[
    "",
    "plain",
    "= Heading\n\nText with *strong* and _emph_ and `raw` and $x^2$.\n",
    "#let f(x) = {\n  if x > 1 { x * 2 } else { \"small\" }\n}\n#f(3)\n",
    "日本語 *強調* #let ａ = 1\n",
    "é😀 #let a = (1,\n",
    "#let x = \"never closed\n",
    "$ a b ) $ #) #( )\n",
    "```rust\nfn main() {}\n```\n",
    "line\r\nline\r\n#let a = 1 + * 2\r\n",
    "= \n- \n+ \n/ T:\n",
];

#[test]
fn spans_are_ordered_disjoint_inside_the_text_and_on_character_boundaries() {
    for text in SAMPLES {
        assert_well_formed(text, &highlight(text));
    }
}

#[test]
fn the_invariants_hold_for_generated_text_too() {
    // A small deterministic generator of messy text from Typst's own punctuation.
    let pieces = ["#", "let", " ", "x", "=", "(", ")", "{", "}", "[", "]", "\"", "$", "*", "_", "`", "//", "/*", "*/", "\n", "\r\n", "é", "😀", "@", "<", ">", "1", "-", "+", "/", ":", ",", "\\"];
    let mut state: u64 = 0x2545_F491_4F6C_DD1D;
    for _ in 0..400 {
        let mut text = String::new();
        for _ in 0..(state % 24 + 1) {
            state = state.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
            text.push_str(pieces[(state >> 33) as usize % pieces.len()]);
        }
        state = state.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1);
        assert_well_formed(&text, &highlight(&text));
    }
}

// MARK: - A range of the text

#[test]
fn a_range_gives_exactly_the_whole_result_cut_to_it() {
    let text = "= é\n*b* #let x = 1 // c\n`r`";
    let full = highlight(text);
    let boundaries: Vec<usize> = (0..=text.len()).filter(|&i| text.is_char_boundary(i)).collect();
    for &start in &boundaries {
        for &end in &boundaries {
            let expected: Vec<HighlightSpan> = full
                .iter()
                .filter_map(|s| {
                    let (a, b) = (s.start.max(start), s.end.min(end));
                    (a < b).then_some(HighlightSpan { start: a, end: b, tag: s.tag })
                })
                .collect();
            assert_eq!(highlight_range(text, start..end), expected, "range {start}..{end}");
        }
    }
}

#[test]
fn a_range_is_clamped_to_the_text_and_an_empty_or_backwards_one_gives_nothing() {
    let text = "#let a = 1";
    assert_eq!(highlight_range(text, 0..10_000), highlight(text));
    assert!(highlight_range(text, 5..5).is_empty());
    assert!(highlight_range(text, 8..2).is_empty());
    assert!(highlight_range(text, 500..900).is_empty());
    assert!(highlight_range("", 0..4).is_empty());
}

#[test]
fn a_range_in_the_middle_of_a_comment_is_still_a_comment() {
    // The tag depends on what surrounds the range, so the whole text is parsed.
    let text = "// aaa bbb ccc";
    assert_eq!(highlight_range(text, 4..9), [HighlightSpan { start: 4, end: 9, tag: HighlightTag::Comment }]);
}

// MARK: - The names the editor's theme is keyed on

#[test]
fn tag_names_are_stable_unique_and_snake_case() {
    use HighlightTag::*;
    let all = [
        Comment, Punctuation, Escape, Strong, Emph, Link, Raw, Label, Ref, Heading, ListMarker, ListTerm, MathDelimiter,
        MathOperator, MathGroupingParens, Keyword, Operator, Number, String, Function, Interpolated, Error,
    ];
    let names: Vec<&str> = all.iter().map(|t| t.name()).collect();
    assert_eq!(
        names,
        [
            "comment", "punctuation", "escape", "strong", "emph", "link", "raw", "label", "ref", "heading", "list_marker",
            "list_term", "math_delimiter", "math_operator", "math_grouping_parens", "keyword", "operator", "number",
            "string", "function", "interpolated", "error"
        ]
    );
    let unique: std::collections::HashSet<_> = names.iter().collect();
    assert_eq!(unique.len(), names.len());
}

#[test]
fn json_has_a_version_and_the_spans() {
    let json = to_json(&highlight("#let a = 1"), false);
    assert_eq!(
        json,
        r#"{"version":1,"spans":[{"start":0,"end":4,"tag":"keyword"},{"start":7,"end":8,"tag":"operator"},{"start":9,"end":10,"tag":"number"}]}"#
    );
    assert_eq!(to_json(&[], false), r#"{"version":1,"spans":[]}"#);
}
