//! Just enough JSON to write what the C ABI returns: no dependency for a dozen lines of syntax.

pub(crate) enum Json {
    Null,
    Number(usize),
    /// A finite number; anything else is written as `null`, since JSON has no NaN.
    Float(f64),
    Str(String),
    Array(Vec<Json>),
    Object(Vec<(&'static str, Json)>),
}

impl Json {
    /// The value as text, compact or indented for people.
    pub(crate) fn render(&self, pretty: bool) -> String {
        let mut out = String::new();
        self.write(&mut out, pretty, 0);
        if pretty {
            out.push('\n');
        }
        out
    }

    fn write(&self, out: &mut String, pretty: bool, depth: usize) {
        match self {
            Json::Null => out.push_str("null"),
            Json::Number(n) => out.push_str(&n.to_string()),
            Json::Float(f) if f.is_finite() => out.push_str(&f.to_string()),
            Json::Float(_) => out.push_str("null"),
            Json::Str(s) => write_string(out, s),
            Json::Array(items) => write_items(out, pretty, depth, '[', ']', items.iter().map(|i| (None, i))),
            Json::Object(fields) => {
                write_items(out, pretty, depth, '{', '}', fields.iter().map(|(k, v)| (Some(*k), v)))
            }
        }
    }
}

fn write_items<'a>(
    out: &mut String,
    pretty: bool,
    depth: usize,
    open: char,
    close: char,
    items: impl Iterator<Item = (Option<&'a str>, &'a Json)>,
) {
    let items: Vec<_> = items.collect();
    out.push(open);
    if items.is_empty() {
        out.push(close);
        return;
    }
    for (i, (key, value)) in items.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        if pretty {
            out.push('\n');
            out.push_str(&"  ".repeat(depth + 1));
        }
        if let Some(key) = key {
            write_string(out, key);
            out.push(':');
            if pretty {
                out.push(' ');
            }
        }
        value.write(out, pretty, depth + 1);
    }
    if pretty {
        out.push('\n');
        out.push_str(&"  ".repeat(depth));
    }
    out.push(close);
}

/// A JSON string literal. Everything below U+0020 is escaped, so the text is valid JSON
/// whatever a message or a file name contains; other characters are written as UTF-8.
fn write_string(out: &mut String, s: &str) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

#[cfg(test)]
mod tests {
    use super::*;

    fn string(s: &str) -> String {
        let mut out = String::new();
        write_string(&mut out, s);
        out
    }

    #[test]
    fn strings_are_escaped() {
        assert_eq!(string("plain"), "\"plain\"");
        assert_eq!(string("a\"b\\c"), "\"a\\\"b\\\\c\"");
        assert_eq!(string("line\nbreak\ttab\r"), "\"line\\nbreak\\ttab\\r\"");
        assert_eq!(string("\u{0}\u{1f}"), "\"\\u0000\\u001f\"");
        assert_eq!(string("é😀"), "\"é😀\"", "non-ASCII stays UTF-8");
    }

    #[test]
    fn pretty_and_compact_agree_apart_from_whitespace() {
        let value = Json::Object(vec![("a", Json::Array(vec![Json::Number(1), Json::Null])), ("b", Json::Str("x".into()))]);
        assert_eq!(value.render(false), r#"{"a":[1,null],"b":"x"}"#);
        let pretty = value.render(true);
        assert_eq!(pretty.split_whitespace().collect::<String>(), value.render(false));
        assert!(pretty.ends_with("}\n"));
    }
}
