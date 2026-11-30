//! The Typst command line as an oracle: the same project is compiled by the real `typst` CLI and
//! by this crate's world, and everything that should not differ is compared.
//!
//! Not part of the normal run. It needs a CLI of exactly the pinned version, which the test
//! refuses to compare against if it is another one:
//!
//! ```text
//! GLOSSA_TYPST_ORACLE=/path/to/typst cargo test --locked --test oracle -- --ignored
//! ```
//!
//! What is compared, per fixture (about 40):
//! - whether it compiled;
//! - the number of pages (the CLI's SVG export writes one file per page);
//! - the PDF itself, with the same creation date given to both, after decompressing its streams
//!   and masking lengths, offsets and identifiers (see `normalized` for why byte equality is too
//!   strict); equal content streams prove the same pages, text and layout;
//! - the diagnostics: severity, file, line, column and message of every one (the CLI's `short`
//!   format has no hints or trace to compare).
//!
//! Both sides use the embedded fonts only (`--ignore-system-fonts`) and an explicit, empty
//! package cache; no fixture needs the network.
//!
//! `GLOSSA_ORACLE_DUMP=<folder>` keeps the two PDFs of every fixture that differs.
//!
//! Where the two are meant to differ is not hidden: see `known_difference_*` at the end.

use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

use glossa_typst_core::diagnostics::{collect, Level};
use glossa_typst_core::packages::PackagesConfig;
use glossa_typst_core::{GlossaWorld, Packages};
use typst::foundations::Datetime;
use typst_layout::PagedDocument;
use typst_pdf::{PdfOptions, Timestamp};

const PINNED: &str = "0.15.1";
/// 2023-11-14 22:13:20 UTC, given to the CLI and to the exporter.
const CREATED: i64 = 1_700_000_000;

// MARK: - Plumbing

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "glossa-typst-oracle-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&path).unwrap();
        TempDir(path.canonicalize().unwrap())
    }
    fn path(&self) -> &Path {
        &self.0
    }
    fn write(&self, rel: &str, contents: &[u8]) {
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

/// A project to compile, as `(path, contents)`; plus files for the package cache (`@preview`)
/// and the local packages (`@local`).
#[derive(Default)]
struct Fixture {
    name: &'static str,
    files: Vec<(&'static str, Vec<u8>)>,
    cache: Vec<(&'static str, &'static str)>,
    local: Vec<(&'static str, &'static str)>,
}

fn fx(name: &'static str, main: &str) -> Fixture {
    Fixture { name, files: vec![("main.typ", main.as_bytes().to_vec())], ..Default::default() }
}

impl Fixture {
    fn file(mut self, path: &'static str, contents: &str) -> Self {
        self.files.push((path, contents.as_bytes().to_vec()));
        self
    }
    fn bytes(mut self, path: &'static str, contents: Vec<u8>) -> Self {
        self.files.push((path, contents));
        self
    }
    fn cached(mut self, path: &'static str, contents: &'static str) -> Self {
        self.cache.push((path, contents));
        self
    }
    fn local(mut self, path: &'static str, contents: &'static str) -> Self {
        self.local.push((path, contents));
        self
    }
}

/// What one side reports.
#[derive(Debug, PartialEq, Eq)]
struct Outcome {
    ok: bool,
    pages: usize,
    pdf: Vec<u8>,
    /// `error|warning  file:line:col  message`, sorted.
    diagnostics: BTreeSet<String>,
}

fn cli_path() -> PathBuf {
    let path = std::env::var_os("GLOSSA_TYPST_ORACLE")
        .expect("set GLOSSA_TYPST_ORACLE to the typst 0.15.1 executable (see the top of this file)");
    let path = PathBuf::from(path);
    let version = Command::new(&path).arg("--version").output().expect("the oracle cannot be run");
    let text = String::from_utf8_lossy(&version.stdout).to_string();
    assert!(
        text.starts_with(&format!("typst {PINNED}")),
        "the oracle must be Typst {PINNED} (the version this crate is built on), not {text:?}"
    );
    path
}

fn cli(cli: &Path, root: &Path, cache: &Path, local: &Path, extra: &[&str], output: &str) -> std::process::Output {
    Command::new(cli)
        .current_dir(root)
        .env_remove("SOURCE_DATE_EPOCH")
        .env_remove("TYPST_PACKAGE_PATH")
        .env_remove("TYPST_PACKAGE_CACHE_PATH")
        .env_remove("TYPST_FONT_PATHS")
        .arg("compile")
        .args(["--root", root.to_str().unwrap()])
        .arg("--ignore-system-fonts")
        .args(["--package-cache-path", cache.to_str().unwrap()])
        .args(["--package-path", local.to_str().unwrap()])
        .args(["--diagnostic-format", "short"])
        .args(["--creation-timestamp", &CREATED.to_string()])
        .args(extra)
        .args(["main.typ", output])
        .output()
        .expect("the oracle cannot be run")
}

/// Typst's line and column of a byte offset: lines end at `\n`, `\r\n`, `\r`, VT, FF, NEL, LS or
/// PS; columns count characters (Unicode scalars), both starting at 1.
fn line_column(text: &str, byte: usize) -> (usize, usize) {
    let mut line = 1;
    let mut column = 1;
    let mut chars = text.char_indices().peekable();
    while let Some((index, c)) = chars.next() {
        if index >= byte {
            break;
        }
        match c {
            '\r' if matches!(chars.peek(), Some((_, '\n'))) => {
                // The `\n` of `\r\n` ends the line; stay on this one until then.
                column += 1;
            }
            '\n' | '\r' | '\u{0b}' | '\u{0c}' | '\u{85}' | '\u{2028}' | '\u{2029}' => {
                line += 1;
                column = 1;
            }
            _ => column += 1,
        }
    }
    (line, column)
}

fn hide(text: &str, root: &Path, cache: &Path, local: &Path) -> String {
    text.replace(root.to_str().unwrap(), "<root>")
        .replace(cache.to_str().unwrap(), "<cache>")
        .replace(local.to_str().unwrap(), "<local>")
}

/// `file:line:col` with the column raised from the CLI's 0-based to 1-based; anything else as it is.
fn one_based_column(place: &str) -> String {
    let mut parts = place.rsplitn(3, ':');
    match (parts.next().and_then(|c| c.parse::<usize>().ok()), parts.next().and_then(|l| l.parse::<usize>().ok()), parts.next()) {
        (Some(column), Some(line), Some(file)) => format!("{file}:{line}:{}", column + 1),
        _ => place.to_string(),
    }
}

fn run_cli(oracle: &Path, root: &Path, cache: &Path, local: &Path) -> Outcome {
    let pdf_path = root.join("oracle-out.pdf");
    let result = cli(oracle, root, cache, local, &[], "oracle-out.pdf");
    let ok = result.status.success();
    let pdf = fs::read(&pdf_path).unwrap_or_default();
    let _ = fs::remove_file(&pdf_path);

    // One SVG per page, in a folder of its own so nothing else is counted.
    let pages = if ok {
        let folder = root.join("oracle-svg");
        fs::create_dir_all(&folder).unwrap();
        let again = cli(oracle, root, cache, local, &["--format", "svg"], "oracle-svg/p-{p}.svg");
        assert!(again.status.success(), "svg export failed: {}", String::from_utf8_lossy(&again.stderr));
        let count = fs::read_dir(&folder).unwrap().count();
        let _ = fs::remove_dir_all(&folder);
        count
    } else {
        0
    };

    let stderr = hide(&String::from_utf8_lossy(&result.stderr), root, cache, local);
    let mut diagnostics = BTreeSet::new();
    for line in stderr.lines() {
        for (marker, level) in [(": error: ", "error"), (": warning: ", "warning")] {
            if let Some(at) = line.find(marker) {
                // `file:line:col` then the message. The CLI's short format counts columns from 0
                // (lines from 1); this crate's are 1-based throughout, as an editor shows them.
                let place = one_based_column(&line[..at]);
                diagnostics.insert(format!("{level}  {place}  {}", &line[at + marker.len()..]));
                break;
            }
        }
    }
    Outcome { ok, pages, pdf, diagnostics }
}

fn run_core(root: &Path, cache: &Path, local: &Path) -> Outcome {
    let packages = Arc::new(Packages::new(PackagesConfig {
        cache_dir: cache.to_path_buf(),
        local_dir: Some(local.to_path_buf()),
        allow_network: false,
    }));
    let world = GlossaWorld::new(root, "main.typ").unwrap().with_packages(packages);
    let warned = typst::compile::<PagedDocument>(&world);

    let datetime = Datetime::from_ymd_hms(2023, 11, 14, 22, 13, 20).unwrap();
    let options = PdfOptions { timestamp: Some(Timestamp::new_utc(datetime)), ..Default::default() };
    let (ok, pages, pdf, errors) = match &warned.output {
        Ok(document) => match typst_pdf::pdf(document, &options) {
            Ok(bytes) => (true, document.pages().len(), bytes, Vec::new()),
            Err(errors) => (false, 0, Vec::new(), errors.to_vec()),
        },
        Err(errors) => (false, 0, Vec::new(), errors.to_vec()),
    };

    let mut diagnostics = BTreeSet::new();
    for d in collect(&world, &errors, &warned.warnings) {
        let level = if d.level == Level::Error { "error" } else { "warning" };
        let place = match &d.location {
            None => String::new(),
            Some(l) => {
                let (shown, path) = match &l.package {
                    None => (l.file.clone(), root.join(&l.file)),
                    Some(spec) => {
                        let (ns, rest) = spec.trim_start_matches('@').split_once('/').unwrap();
                        let (name, version) = rest.split_once(':').unwrap();
                        let base = if ns == "local" { local } else { cache };
                        (
                            format!("{spec}/{}", l.file),
                            base.join(if ns == "local" { "" } else { ns }).join(name).join(version).join(&l.file),
                        )
                    }
                };
                let text = fs::read_to_string(&path).unwrap_or_default();
                let (line, column) = line_column(&text, l.start);
                format!("{shown}:{line}:{column}")
            }
        };
        diagnostics.insert(format!("{level}  {place}  {}", hide(&d.message, root, cache, local)));
    }
    Outcome { ok, pages, pdf, diagnostics }
}

/// Builds the project and both sides' view of it.
fn both(oracle: &Path, fixture: &Fixture) -> (Outcome, Outcome) {
    let project = TempDir::new();
    let cache = TempDir::new();
    let local = TempDir::new();
    for (path, contents) in &fixture.files {
        project.write(path, contents);
    }
    for (path, contents) in &fixture.cache {
        cache.write(path, contents.as_bytes());
    }
    for (path, contents) in &fixture.local {
        local.write(path, contents.as_bytes());
    }
    (run_cli(oracle, project.path(), cache.path(), local.path()), run_core(project.path(), cache.path(), local.path()))
}

/// Describes how two outcomes differ, or `None` if they agree.
fn difference(cli: &Outcome, core: &Outcome) -> Option<String> {
    let mut problems = Vec::new();
    if cli.ok != core.ok {
        problems.push(format!("compiled: cli {} / core {}", cli.ok, core.ok));
    }
    if cli.pages != core.pages {
        problems.push(format!("pages: cli {} / core {}", cli.pages, core.pages));
    }
    let (cli_pdf, core_pdf) = (normalized(&cli.pdf), normalized(&core.pdf));
    if cli_pdf != core_pdf {
        let at = cli_pdf.bytes().zip(core_pdf.bytes()).position(|(a, b)| a != b).unwrap_or(cli_pdf.len().min(core_pdf.len()));
        let show = |text: &str| text.chars().skip(at.saturating_sub(40)).take(100).collect::<String>();
        problems.push(format!("pdf differs at {at}:\n    cli:  {:?}\n    core: {:?}", show(&cli_pdf), show(&core_pdf)));
    }
    if cli.diagnostics != core.diagnostics {
        problems.push(format!("diagnostics:\n    cli:  {:#?}\n    core: {:#?}", cli.diagnostics, core.diagnostics));
    }
    if problems.is_empty() { None } else { Some(problems.join("\n  ")) }
}

/// A valid 1x1 PNG (base64 decoded by hand: the crate has no base64 dependency).
fn tiny_png() -> Vec<u8> {
    let text = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";
    let mut out = Vec::new();
    let (mut buffer, mut bits) = (0u32, 0);
    for c in text.bytes().filter(|&c| c != b'=') {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            _ => 63,
        } as u32;
        buffer = buffer << 6 | v;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
            buffer &= (1 << bits) - 1;
        }
    }
    out
}


// MARK: - Comparing PDFs

/// The same document can be written with different bytes: the compressed streams depend on the
/// version of the deflate library, and the document's identifier is a hash of them. (This is not
/// hypothetical: the CLI's own lockfile pins other `flate2` and `zlib-rs` versions than this
/// crate's, and the two PDFs of a long document then differ in exactly the compressed bytes and
/// the identifier, with every stream equal once decompressed.) So PDFs are compared after
/// decompressing every stream and masking what is only bookkeeping: stream lengths, the
/// cross-reference table and the identifiers.
fn normalized(pdf: &[u8]) -> String {
    let mut out = String::new();
    let mut at = 0;
    while let Some(found) = find(pdf, b"stream\n", at) {
        // `endstream\n` also contains `stream\n`.
        if found >= 3 && &pdf[found - 3..found] == b"end" {
            out.push_str(&mask_text(&String::from_utf8_lossy(&pdf[at..found + 7])));
            at = found + 7;
            continue;
        }
        let dict_start = rfind(pdf, b"obj\n", found).map_or(at, |i| i.max(at));
        let dict = String::from_utf8_lossy(&pdf[dict_start..found]).to_string();
        let length = dict
            .split("/Length ")
            .nth(1)
            .and_then(|rest| rest.split(|c: char| !c.is_ascii_digit()).next())
            .and_then(|digits| digits.parse::<usize>().ok())
            .expect("a stream without a /Length");
        let data = &pdf[found + 7..found + 7 + length];
        out.push_str(&mask_text(&String::from_utf8_lossy(&pdf[at..found + 7])));
        if dict.contains("/FlateDecode") {
            let plain = inflate(data).expect("a stream that does not inflate");
            out.push_str(&format!("[stream, {} bytes inflated: ", plain.len()));
            match String::from_utf8(plain) {
                Ok(text) => out.push_str(&mask_text(&text)),
                Err(raw) => out.push_str(&format!("{:x}", fingerprint(raw.as_bytes()))),
            }
            out.push(']');
        } else {
            match std::str::from_utf8(data) {
                Ok(text) => out.push_str(&mask_text(text)),
                Err(_) => out.push_str(&format!("[raw {:x}]", fingerprint(data))),
            }
        }
        at = found + 7 + length;
    }
    out.push_str(&mask_text(&String::from_utf8_lossy(&pdf[at..])));
    // The cross-reference table lists offsets, which follow from the lengths above.
    // (The table's lines end in CRLF, and `startxref` also contains "xref": hence the leading newline.)
    match out.rfind("\nxref") {
        Some(i) if out[i..].contains("trailer") => format!("{}[xref table, trailer and startxref masked]", &out[..i]),
        _ => out,
    }
}

/// Masks what carries no content: lengths and the two identifiers.
fn mask_text(text: &str) -> String {
    let mut s = text.to_string();
    for (start, end) in [("/Length ", "/>\n ]"), ("InstanceID>", "<"), ("DocumentID>", "<"), ("/ID[", "]")] {
        let mut from = 0;
        while let Some(i) = s[from..].find(start) {
            let value_start = from + i + start.len();
            let value_end = s[value_start..]
                .find(|c: char| if start == "/Length " { !c.is_ascii_digit() } else { end.contains(c) && end != "/>\n ]" || c == end.chars().next().unwrap() })
                .map_or(s.len(), |j| value_start + j);
            s.replace_range(value_start..value_end, "~");
            from = value_start + 1;
        }
    }
    s
}

fn find(haystack: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    haystack.get(from..)?.windows(needle.len()).position(|w| w == needle).map(|i| i + from)
}

fn rfind(haystack: &[u8], needle: &[u8], before: usize) -> Option<usize> {
    haystack[..before].windows(needle.len()).rposition(|w| w == needle)
}

/// FNV-1a: a fingerprint for binary streams, so a difference shows without printing them.
fn fingerprint(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf29ce484222325, |h, &b| (h ^ b as u64).wrapping_mul(0x100000001b3))
}

/// zlib's inflate (RFC 1950/1951), after zlib's own `puff.c`: enough to read what the PDF writer
/// produced without taking a dependency for a test. `None` if the data is not valid.
fn inflate(data: &[u8]) -> Option<Vec<u8>> {
    struct Bits<'a> { data: &'a [u8], pos: usize, bit: u32 }
    impl Bits<'_> {
        fn one(&mut self) -> Option<u32> {
            let byte = *self.data.get(self.pos)?;
            let value = (byte >> self.bit) as u32 & 1;
            self.bit += 1;
            if self.bit == 8 { self.bit = 0; self.pos += 1; }
            Some(value)
        }
        fn bits(&mut self, count: u32) -> Option<u32> {
            let mut v = 0;
            for i in 0..count { v |= self.one()? << i; }
            Some(v)
        }
    }
    struct Huffman { count: [u16; 16], symbol: Vec<u16> }
    impl Huffman {
        fn new(lengths: &[u8]) -> Huffman {
            let mut count = [0u16; 16];
            for &l in lengths { count[l as usize] += 1; }
            let mut offsets = [0u16; 16];
            for i in 1..15 { offsets[i + 1] = offsets[i] + count[i]; }
            let mut symbol = vec![0u16; lengths.len()];
            for (s, &l) in lengths.iter().enumerate() {
                if l != 0 { symbol[offsets[l as usize] as usize] = s as u16; offsets[l as usize] += 1; }
            }
            Huffman { count, symbol }
        }
        fn decode(&self, r: &mut Bits) -> Option<u16> {
            let (mut code, mut first, mut index) = (0i32, 0i32, 0i32);
            for len in 1..16 {
                code |= r.one()? as i32;
                let count = self.count[len] as i32;
                if code - count < first { return self.symbol.get((index + (code - first)) as usize).copied(); }
                index += count;
                first += count;
                first <<= 1;
                code <<= 1;
            }
            None
        }
    }
    const LBASE: [u16; 29] = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258];
    const LEXT: [u8; 29] = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0];
    const DBASE: [u16; 30] = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577];
    const DEXT: [u8; 30] = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13];

    if data.len() < 2 || data[0] & 0x0f != 8 { return None; }
    let mut r = Bits { data: &data[2..], pos: 0, bit: 0 };
    let mut out: Vec<u8> = Vec::new();
    loop {
        let last = r.one()?;
        match r.bits(2)? {
            0 => {
                if r.bit != 0 { r.bit = 0; r.pos += 1; }
                let len = *r.data.get(r.pos)? as usize | (*r.data.get(r.pos + 1)? as usize) << 8;
                let inverse = *r.data.get(r.pos + 2)? as usize | (*r.data.get(r.pos + 3)? as usize) << 8;
                if len ^ inverse != 0xffff { return None; }
                out.extend_from_slice(r.data.get(r.pos + 4..r.pos + 4 + len)?);
                r.pos += 4 + len;
            }
            kind @ (1 | 2) => {
                let (lit, dist) = if kind == 1 {
                    let mut lengths = [8u8; 288];
                    lengths[144..256].fill(9);
                    lengths[256..280].fill(7);
                    (Huffman::new(&lengths), Huffman::new(&[5u8; 30]))
                } else {
                    let (nlen, ndist, ncode) = (r.bits(5)? as usize + 257, r.bits(5)? as usize + 1, r.bits(4)? as usize + 4);
                    const ORDER: [usize; 19] = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15];
                    let mut lengths = [0u8; 320];
                    for &slot in ORDER.iter().take(ncode) { lengths[slot] = r.bits(3)? as u8; }
                    let code = Huffman::new(&lengths[..19]);
                    let mut all = [0u8; 320];
                    let mut i = 0;
                    while i < nlen + ndist {
                        let symbol = code.decode(&mut r)?;
                        if symbol < 16 { all[i] = symbol as u8; i += 1; continue; }
                        let (value, repeat) = match symbol {
                            16 => (*all.get(i.checked_sub(1)?)?, 3 + r.bits(2)? as usize),
                            17 => (0, 3 + r.bits(3)? as usize),
                            _ => (0, 11 + r.bits(7)? as usize),
                        };
                        if i + repeat > nlen + ndist { return None; }
                        all[i..i + repeat].fill(value);
                        i += repeat;
                    }
                    (Huffman::new(&all[..nlen]), Huffman::new(&all[nlen..nlen + ndist]))
                };
                loop {
                    let symbol = lit.decode(&mut r)? as usize;
                    if symbol < 256 { out.push(symbol as u8); continue; }
                    if symbol == 256 { break; }
                    let s = symbol - 257;
                    if s >= 29 { return None; }
                    let length = LBASE[s] as usize + r.bits(LEXT[s] as u32)? as usize;
                    let d = dist.decode(&mut r)? as usize;
                    if d >= 30 { return None; }
                    let distance = DBASE[d] as usize + r.bits(DEXT[d] as u32)? as usize;
                    if distance > out.len() { return None; }
                    for _ in 0..length { out.push(out[out.len() - distance]); }
                }
            }
            _ => return None,
        }
        if last == 1 { return Some(out); }
    }
}

// MARK: - The fixtures

fn fixtures() -> Vec<Fixture> {
    let svg = r##"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="#336"/></svg>"##;
    let bib = "@book{knuth, author = {Donald Knuth}, title = {The Art of Computer Programming}, year = {1968}, publisher = {Addison-Wesley}}\n";
    let package = "[package]\nname = \"zip\"\nversion = \"0.1.0\"\nentrypoint = \"lib.typ\"\n";
    vec![
        // Documents that compile
        fx("empty", ""),
        fx("heading-and-paragraph", "= Title\nSome *bold* and _italic_ text, and `raw`.\n"),
        fx("several-pages", "#set page(width: 8cm, height: 5cm)\n#for i in range(30) [Page #i #pagebreak()]\n"),
        fx("mixed-page-sizes", "#set page(width: 8cm, height: 5cm)\nA\n#page(width: 12cm, height: 3cm)[B]\n#page(flipped: true)[C]\n"),
        fx("math", "$ integral_0^1 x^2 dif x = 1/3 $\n$ sum_(k=1)^n k = (n(n+1))/2 $\n"),
        fx("table", "#table(columns: 3, [a], [b], [c], [1], [2], [3])\n"),
        fx("scripting", "#let fib(n) = if n < 2 { n } else { fib(n - 1) + fib(n - 2) }\n#let items = range(10).map(fib)\n#items.map(str).join(\", \")\n#let f = x => x * 2\n#f(21)\n"),
        fx("accents-emoji-cjk", "Caffè è così. 😀 🇮🇹 ❤️\n日本語のテキスト、中文文本。\nمرحبا بالعالم\n"),
        fx("long-text", "#lorem(3000)\n"),
        fx("footnotes-and-outline", "#outline()\n= One\nText#footnote[First note.]\n= Two\nMore#footnote[Second note.]\n#pagebreak()\n== Deep\nx\n"),
        fx("counters-and-state", "#let n = counter(\"n\")\n#n.step() #context n.display()\n#n.step() #context n.display()\n#let s = state(\"k\", 0)\n#s.update(5) #context s.get()\n"),
        fx("show-and-set-rules", "#set text(size: 14pt, font: \"Libertinus Serif\")\n#show heading: it => [#it.body!]\n= Hi\n#show \"cat\": [*dog*]\ncat\n"),
        fx("embedded-math-font", "#set text(font: \"New Computer Modern\")\nText $x^2$ and #text(font: \"DejaVu Sans Mono\")[mono].\n"),
        fx("image-png", "#image(\"pic.png\", width: 2cm)\n").bytes("pic.png", tiny_png()),
        fx("image-svg", "#image(\"pic.svg\", width: 3cm)\n").file("pic.svg", svg),
        fx("include", "A\n#include \"chapter.typ\"\nB\n").file("chapter.typ", "= Chapter\nBody.\n"),
        fx("import", "#import \"lib.typ\": twice\n#twice[x]\n").file("lib.typ", "#let twice(body) = [#body#body]\n"),
        fx("nested-and-root-paths", "#include \"parts/a.typ\"\n#include \"/parts/b.typ\"\n")
            .file("parts/a.typ", "#include \"c.typ\"\n").file("parts/c.typ", "in c\n").file("parts/b.typ", "in b\n"),
        fx("bibliography", "As in @knuth.\n#bibliography(\"refs.bib\")\n").file("refs.bib", bib),
        fx("data-files", "#let d = json(\"d.json\")\n#d.name\n#csv(\"d.csv\").len()\n#read(\"d.txt\")\n#yaml(\"d.yaml\").k\n")
            .file("d.json", "{\"name\": \"Ada\"}").file("d.csv", "a,b\n1,2\n3,4\n").file("d.txt", "plain\n").file("d.yaml", "k: v\n"),
        fx("preview-package-in-cache", "#import \"@preview/zip:0.1.0\": pair\n#pair[a][b]\n")
            .cached("preview/zip/0.1.0/typst.toml", package)
            .cached("preview/zip/0.1.0/lib.typ", "#let pair(a, b) = [#a#b]\n"),
        fx("local-package", "#import \"@local/zip:0.1.0\": pair\n#pair[a][b]\n")
            .local("zip/0.1.0/typst.toml", package)
            .local("zip/0.1.0/lib.typ", "#let pair(a, b) = [#a-#b]\n"),
        fx("package-with-its-own-file", "#import \"@preview/zip:0.1.0\": pair\n#pair[a][b]\n")
            .cached("preview/zip/0.1.0/typst.toml", package)
            .cached("preview/zip/0.1.0/lib.typ", "#import \"util.typ\": u\n#let pair(a, b) = u(a, b)\n")
            .cached("preview/zip/0.1.0/util.typ", "#let u(a, b) = [#a+#b]\n"),
        // Documents with problems
        fx("syntax-unclosed-delimiter", "= Title\n#let x = (1, 2\n"),
        fx("syntax-in-an-included-file", "#include \"bad.typ\"\n").file("bad.typ", "ok\n#let = 3\n"),
        fx("type-error", "// è😀 café\n#let a = 1 + \"x\"\n"),
        fx("undefined-variable", "Hello #nope\n"),
        fx("missing-include", "#include \"nope.typ\"\n"),
        fx("missing-image", "#image(\"nope.png\")\n"),
        fx("missing-bibliography", "#bibliography(\"nope.bib\")\n"),
        fx("missing-data-file", "#json(\"nope.json\")\n"),
        fx("bad-json", "#json(\"d.json\")\n").file("d.json", "{ not json"),
        fx("local-package-missing", "#import \"@local/nothere:1.0.0\": x\n"),
        fx("local-package-without-the-name", "#import \"@local/zip:0.1.0\": nope\n")
            .local("zip/0.1.0/typst.toml", package).local("zip/0.1.0/lib.typ", "#let other = 1\n"),
        fx("panic-with-a-trace", "#let boom(x) = panic(\"boom \" + str(x))\n#let outer() = boom(1)\n#outer()\n"),
        fx("assertion-failure", "#assert(1 + 1 == 3, message: \"math is broken\")\n"),
        fx("path-outside-the-root", "#read(\"../outside.txt\")\n"),
        fx("backslash-in-a-path", "#include \"dir\\\\file.typ\"\n"),
        fx("wrong-argument", "#image(\"pic.png\", width: \"wide\")\n").bytes("pic.png", tiny_png()),
        // Warnings
        fx("unknown-font-family", "#set text(font: \"NoSuchFamily\")\nStill compiles.\n"),
        fx("warning-and-error-together", "#set text(font: \"NoSuchFamily\")\n#nope\n"),
        fx("errors-after-multibyte-text", "ünïcödé 😀😀 text\n日本語 #undefined-here\n"),
        fx("crlf-line-endings", "line one\r\nline two #oops\r\nline three\r\n"),
    ]
}

#[test]
#[ignore = "needs the typst 0.15.1 CLI: set GLOSSA_TYPST_ORACLE (see the top of this file)"]
fn the_core_and_the_cli_agree_on_every_fixture() {
    let oracle = cli_path();
    let all = fixtures();
    assert!(all.len() >= 30, "the oracle is meant to cover about thirty fixtures, has {}", all.len());
    let mut names = BTreeSet::new();
    let mut failures = Vec::new();
    let mut identical_files = 0;
    let (mut compiled, mut failed, mut warned) = (0, 0, 0);
    for fixture in &all {
        assert!(names.insert(fixture.name), "duplicate fixture {}", fixture.name);
        let (from_cli, from_core) = both(&oracle, fixture);
        if from_cli.ok { compiled += 1 } else { failed += 1 }
        if from_cli.ok && from_cli.pdf == from_core.pdf { identical_files += 1 }
        if from_cli.diagnostics.iter().any(|d| d.starts_with("warning")) { warned += 1 }
        if let Some(why) = difference(&from_cli, &from_core) {
            // To look at the two PDFs: GLOSSA_ORACLE_DUMP=<folder> keeps them for the ones that differ.
            if let Some(folder) = std::env::var_os("GLOSSA_ORACLE_DUMP") {
                let folder = PathBuf::from(folder);
                let _ = fs::create_dir_all(&folder);
                let _ = fs::write(folder.join(format!("{}.cli.pdf", fixture.name)), &from_cli.pdf);
                let _ = fs::write(folder.join(format!("{}.core.pdf", fixture.name)), &from_core.pdf);
            }
            failures.push(format!("{}:\n  {why}", fixture.name));
        }
    }
    // The comparison would be empty if every fixture failed to compile, or none did.
    assert!(compiled >= 15 && failed >= 12 && warned >= 2, "the mix of fixtures is off: {compiled} ok, {failed} failing, {warned} with warnings");
    println!("{} fixtures: {compiled} compile ({identical_files} with byte-identical PDFs), {failed} fail, {warned} with warnings", all.len());
    assert!(failures.is_empty(), "the core and the CLI differ on {} of {} fixtures:\n{}", failures.len(), all.len(), failures.join("\n"));
}

/// The comparison must be able to fail: a different document must not look the same.
#[test]
#[ignore = "needs the typst 0.15.1 CLI: set GLOSSA_TYPST_ORACLE (see the top of this file)"]
fn the_comparison_notices_a_difference() {
    let oracle = cli_path();
    let a = both(&oracle, &fx("a", "Hello\n"));
    let b = both(&oracle, &fx("b", "Hello!\n"));
    assert!(difference(&a.0, &a.1).is_none());
    assert!(difference(&a.0, &b.1).is_some_and(|d| d.contains("pdf")), "a changed character must change the PDF");
    let c = both(&oracle, &fx("c", "Hello\n#pagebreak()\nWorld\n"));
    assert!(difference(&a.0, &c.1).is_some_and(|d| d.contains("pages")));
    let e = both(&oracle, &fx("e", "#nope\n"));
    assert!(difference(&a.0, &e.1).is_some_and(|d| d.contains("compiled") && d.contains("diagnostics")));
}

// MARK: - Where the two are meant to differ

/// The CLI confines reads by path; this crate resolves links first, so a symlink that leads out
/// of the project is refused here and followed by the CLI. Kept as a test so the difference is
/// a decision on record, not a surprise.
#[test]
#[ignore = "needs the typst 0.15.1 CLI: set GLOSSA_TYPST_ORACLE (see the top of this file)"]
fn known_difference_a_symlink_out_of_the_project() {
    let oracle = cli_path();
    let outside = TempDir::new();
    outside.write("secret.txt", b"secret");
    let project = TempDir::new();
    project.write("main.typ", b"#read(\"link.txt\")\n");
    std::os::unix::fs::symlink(outside.path().join("secret.txt"), project.path().join("link.txt")).unwrap();
    let (cache, local) = (TempDir::new(), TempDir::new());
    let from_cli = run_cli(&oracle, project.path(), cache.path(), local.path());
    let from_core = run_core(project.path(), cache.path(), local.path());
    assert!(from_cli.ok, "the CLI follows the link: {:?}", from_cli.diagnostics);
    assert!(!from_core.ok, "this crate must refuse it");
    assert!(from_core.diagnostics.iter().any(|d| d.contains("access denied")), "{:?}", from_core.diagnostics);
}

// MARK: - The helpers (these need no CLI)

#[test]
fn inflate_reads_stored_and_compressed_blocks() {
    // zlib.compress(b"hello") (fixed Huffman) and the same bytes in a stored block.
    let fixed = [0x78, 0x9c, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x06, 0x2c, 0x02, 0x15];
    let stored = [0x78, 0x01, 0x01, 0x05, 0x00, 0xfa, 0xff, b'h', b'e', b'l', b'l', b'o', 0x06, 0x2c, 0x02, 0x15];
    assert_eq!(inflate(&fixed).unwrap(), b"hello");
    assert_eq!(inflate(&stored).unwrap(), b"hello");
    assert!(inflate(&[0x78, 0x9c, 0xcb]).is_none(), "truncated data is refused");
    assert!(inflate(b"not zlib at all").is_none());
}

#[test]
fn normalizing_ignores_compression_and_identifiers_but_not_content() {
    let fixed: &[u8] = &[0x78, 0x9c, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x06, 0x2c, 0x02, 0x15];
    let stored: &[u8] = &[0x78, 0x01, 0x01, 0x05, 0x00, 0xfa, 0xff, b'h', b'e', b'l', b'l', b'o', 0x06, 0x2c, 0x02, 0x15];
    let pdf = |stream: &[u8], id: &str| {
        let mut bytes = b"%PDF-1.7\n1 0 obj\n".to_vec();
        bytes.extend(format!("<</Filter/FlateDecode/Length {}>>\nstream\n", stream.len()).bytes());
        bytes.extend(stream);
        bytes.extend(format!("\nendstream\nendobj\nxref\n0 2\n0000000000 65535 f \ntrailer\n<</ID[({id})({id})]>>\nstartxref\n{}\n%%EOF\n", stream.len()).bytes());
        bytes
    };
    assert_eq!(normalized(&pdf(fixed, "AAA")), normalized(&pdf(stored, "BBBBBB")), "same content, other bytes");

    // A different payload (the same length, so the lengths cannot give it away) must show.
    let other: &[u8] = &[0x78, 0x01, 0x01, 0x05, 0x00, 0xfa, 0xff, b'h', b'e', b'l', b'l', b'!', 0x00, 0x00, 0x00, 0x00];
    assert_ne!(normalized(&pdf(stored, "AAA")), normalized(&pdf(other, "AAA")));
}
