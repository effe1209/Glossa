//! Compiler diagnostics as plain data, and as JSON for the C ABI.
//!
//! Positions are **byte offsets into the file's UTF-8 text**, exactly as Typst reports
//! them. Converting them to the editor's UTF-16 units, and to lines and columns, is the
//! Swift bridge's one job (T2.9): doing it in a single place is what keeps emoji and
//! accents from shifting every underline (risk R10). Nothing here parses message text.
//!
//! A diagnostic's file is the project-relative path (no leading slash), plus the package
//! it belongs to if it is not the project's own, so a client can tell "open this file
//! and select the range" from "this is inside a package you do not own".
//!
//! The JSON is `{"version": 1, "diagnostics": [...]}`; see [`to_json`].

use typst::diag::{Severity, SourceDiagnostic, Tracepoint};
use typst::syntax::{DiagSpan, FileId, VirtualRoot};
use typst::{World, WorldExt};

use crate::json::Json;

/// Bumped when the JSON shape changes in a way a reader must notice.
pub(crate) const JSON_VERSION: usize = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Level {
    Error,
    Warning,
}

impl Level {
    fn as_str(self) -> &'static str {
        match self {
            Level::Error => "error",
            Level::Warning => "warning",
        }
    }
}

/// A range of bytes in one file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Location {
    /// Path inside the project (or the package), without a leading `/`.
    pub file: String,
    /// `@namespace/name:version` when the file is in a package, `None` for the project.
    pub package: Option<String>,
    /// Byte offsets, start inclusive and end exclusive, into the file's UTF-8 text.
    pub start: usize,
    pub end: usize,
}

/// A hint or a step of the call trace: a message, and where it points if it points anywhere.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Related {
    pub message: String,
    pub location: Option<Location>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Diagnostic {
    pub level: Level,
    pub message: String,
    /// `None` for a problem that points into no file.
    pub location: Option<Location>,
    pub hints: Vec<Related>,
    /// The calls, imports and show rules that led to the problem, innermost first.
    pub trace: Vec<Related>,
}

/// The file a `FileId` names: its path without a leading `/`, and its package if it has one.
pub(crate) fn file_ref(id: FileId) -> (String, Option<String>) {
    let package = match id.root() {
        VirtualRoot::Project => None,
        VirtualRoot::Package(spec) => Some(spec.to_string()),
    };
    (id.vpath().get_without_slash().to_string(), package)
}

fn location(world: &dyn World, span: DiagSpan) -> Option<Location> {
    let id: FileId = span.id()?;
    let range = world.range(span)?;
    let (file, package) = file_ref(id);
    Some(Location { file, package, start: range.start, end: range.end })
}

impl Diagnostic {
    /// Reads `diagnostic` against `world`, which is needed to turn a span into byte offsets.
    pub fn from_source(world: &dyn World, diagnostic: &SourceDiagnostic) -> Self {
        Diagnostic {
            level: match diagnostic.severity {
                Severity::Error => Level::Error,
                Severity::Warning => Level::Warning,
            },
            message: diagnostic.message.to_string(),
            location: location(world, diagnostic.span),
            hints: diagnostic
                .hints
                .iter()
                .map(|h| Related { message: h.v.to_string(), location: location(world, h.span) })
                .collect(),
            trace: diagnostic
                .trace
                .iter()
                .map(|t| Related { message: describe(&t.v), location: location(world, t.span.into()) })
                .collect(),
        }
    }
}

fn describe(point: &Tracepoint) -> String {
    point.to_string()
}

/// Every error, then every warning, each in the order Typst reported it.
pub fn collect(
    world: &dyn World,
    errors: &[SourceDiagnostic],
    warnings: &[SourceDiagnostic],
) -> Vec<Diagnostic> {
    errors.iter().chain(warnings).map(|d| Diagnostic::from_source(world, d)).collect()
}

// MARK: - JSON

/// The diagnostics as JSON text, compact. `pretty` indents it for people (and snapshots).
///
/// ```text
/// { "version": 1,
///   "diagnostics": [
///     { "severity": "error" | "warning",
///       "message": "...",
///       "location": { "file": "main.typ", "package": null, "start": 12, "end": 17 } | null,
///       "hints": [ { "message": "...", "location": ... | null } ],
///       "trace": [ { "message": "while calling `f`", "location": ... | null } ] } ] }
/// ```
pub fn to_json(diagnostics: &[Diagnostic], pretty: bool) -> String {
    let list = diagnostics.iter().map(diagnostic_json).collect();
    let root = Json::Object(vec![
        ("version", Json::Number(JSON_VERSION)),
        ("diagnostics", Json::Array(list)),
    ]);
    root.render(pretty)
}

fn diagnostic_json(d: &Diagnostic) -> Json {
    Json::Object(vec![
        ("severity", Json::Str(d.level.as_str().to_string())),
        ("message", Json::Str(d.message.clone())),
        ("location", location_json(&d.location)),
        ("hints", Json::Array(d.hints.iter().map(related_json).collect())),
        ("trace", Json::Array(d.trace.iter().map(related_json).collect())),
    ])
}

fn related_json(r: &Related) -> Json {
    Json::Object(vec![("message", Json::Str(r.message.clone())), ("location", location_json(&r.location))])
}

fn location_json(location: &Option<Location>) -> Json {
    match location {
        None => Json::Null,
        Some(l) => Json::Object(vec![
            ("file", Json::Str(l.file.clone())),
            ("package", l.package.clone().map_or(Json::Null, Json::Str)),
            ("start", Json::Number(l.start)),
            ("end", Json::Number(l.end)),
        ]),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_empty_list_is_compact_even_when_pretty() {
        assert_eq!(to_json(&[], false), r#"{"version":1,"diagnostics":[]}"#);
        assert_eq!(to_json(&[], true), "{\n  \"version\": 1,\n  \"diagnostics\": []\n}\n");
    }

    #[test]
    fn a_diagnostic_without_a_location_writes_null() {
        let d = Diagnostic {
            level: Level::Warning,
            message: "no file".into(),
            location: None,
            hints: vec![],
            trace: vec![],
        };
        assert_eq!(
            to_json(&[d], false),
            r#"{"version":1,"diagnostics":[{"severity":"warning","message":"no file","location":null,"hints":[],"trace":[]}]}"#
        );
    }
}
