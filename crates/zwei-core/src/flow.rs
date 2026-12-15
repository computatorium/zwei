//! Flow files: Lua that builds a node graph. Parsing projects a file onto a
//! graph; rendering writes a graph back as formatted Lua. Statements that are
//! not nodes or wires are kept verbatim as code.
use crate::options::{lua_key as key, lua_string, lua_value};
use serde_json::{json, Map, Value as JV};
use std::collections::{HashMap, VecDeque};

#[derive(Clone, Copy, PartialEq, Debug)]
pub(crate) enum Tk {
    Name,
    Num,
    Str,
    Comment,
    Sym,
}

#[derive(Clone, Debug)]
pub(crate) struct Tok {
    pub(crate) kind: Tk,
    pub(crate) start: usize,
    pub(crate) end: usize,
    line_start: bool,
}

fn long_level(b: &[u8], i: usize) -> Option<usize> {
    if b.get(i) != Some(&b'[') {
        return None;
    }
    let mut j = i + 1;
    while b.get(j) == Some(&b'=') {
        j += 1;
    }
    (b.get(j) == Some(&b'[')).then_some(j - i - 1)
}

fn long_end(b: &[u8], from: usize, level: usize) -> usize {
    let mut i = from;
    while i < b.len() {
        if b[i] == b']' {
            let mut j = i + 1;
            while j < b.len() && b[j] == b'=' {
                j += 1;
            }
            if j - i - 1 == level && b.get(j) == Some(&b']') {
                return j + 1;
            }
        }
        i += 1;
    }
    b.len()
}

pub(crate) fn lex(src: &str) -> Vec<Tok> {
    let b = src.as_bytes();
    let mut out = Vec::new();
    // A byte order mark is whitespace; offsets stay those of `src`.
    let mut i = if src.starts_with('\u{feff}') { 3 } else { 0 };
    let mut fresh = true;
    while i < b.len() {
        let c = b[i];
        if c == b'\n' {
            fresh = true;
            i += 1;
            continue;
        }
        if c.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        let start = i;
        let kind = if c == b'-' && b.get(i + 1) == Some(&b'-') {
            i += 2;
            if let Some(level) = long_level(b, i) {
                i = long_end(b, i + level + 2, level);
            } else {
                while i < b.len() && b[i] != b'\n' {
                    i += 1;
                }
            }
            Tk::Comment
        } else if c == b'"' || c == b'\'' {
            i += 1;
            while i < b.len() && b[i] != c && b[i] != b'\n' {
                if b[i] == b'\\' {
                    i += 1;
                    if b.get(i) == Some(&b'z') {
                        while b.get(i + 1).is_some_and(u8::is_ascii_whitespace) {
                            i += 1;
                        }
                    }
                }
                i += 1;
            }
            i = (i + 1).min(b.len());
            Tk::Str
        } else if let Some(level) = long_level(b, i) {
            i = long_end(b, i + level + 2, level);
            Tk::Str
        } else if c.is_ascii_digit() || (c == b'.' && b.get(i + 1).is_some_and(u8::is_ascii_digit))
        {
            while i < b.len()
                && (b[i].is_ascii_alphanumeric()
                    || b[i] == b'.'
                    || ((b[i] == b'-' || b[i] == b'+')
                        && matches!(b[i - 1], b'e' | b'E' | b'p' | b'P')))
            {
                i += 1;
            }
            Tk::Num
        } else if c.is_ascii_alphabetic() || c == b'_' || c >= 0x80 {
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_' || b[i] >= 0x80) {
                i += 1;
            }
            Tk::Name
        } else {
            let three = b.get(i..i + 3);
            let two = b.get(i..i + 2);
            i += if three == Some(b"...") {
                3
            } else if two.is_some_and(|v| {
                [
                    b"==", b"~=", b"<=", b">=", b"..", b"::", b"//", b"<<", b">>",
                ]
                .iter()
                .any(|&op| op == v)
            }) {
                2
            } else {
                1
            };
            Tk::Sym
        };
        out.push(Tok {
            kind,
            start,
            end: i,
            line_start: fresh,
        });
        fresh = false;
    }
    out
}

fn text<'a>(src: &'a str, t: &Tok) -> &'a str {
    &src[t.start..t.end]
}

const OPENERS: &[&str] = &["function", "do", "then", "repeat"];
const CLOSERS: &[&str] = &["end", "until"];
const CONTINUES: &[&str] = &[
    "=", ",", "(", "{", "[", "..", "+", "-", "*", "/", "//", "%", "^", "and", "or", "not", "==",
    "~=", "<", ">", "<=", ">=", "local", "return",
];

/// Tokens that cannot begin a statement, so a line starting with one continues the last.
const TAILS: &[&str] = &[
    ".", ":", "..", "=", ",", "+", "-", "*", "/", "//", "%", "^", "==", "~=", "<", ">", "<=", ">=",
    "&", "|", "~", "<<", ">>", ")", "}", "]", "{", "and", "or",
];

/// Split into top-level statements; each keeps its leading comments.
fn statements(src: &str, toks: &[Tok]) -> Vec<(usize, usize, usize)> {
    let mut out = Vec::new();
    let mut depth: i32 = 0;
    let mut stmt_start: Option<usize> = None;
    let mut lead: Option<usize> = None;
    let mut cut: Option<usize> = None;
    let mut prev: Option<&str> = None;
    for (k, t) in toks.iter().enumerate() {
        let open = |prev: Option<&str>| !prev.is_some_and(|p| CONTINUES.contains(&p));
        if t.kind == Tk::Comment {
            if depth == 0 && t.line_start {
                if stmt_start.is_some() && open(prev) {
                    cut = cut.or(Some(k));
                } else if stmt_start.is_none() && lead.is_none() {
                    lead = Some(k);
                }
            }
            continue;
        }
        let s = text(src, t);
        let head = stmt_start.map_or("", |i| text(src, &toks[i]));
        let tail = t.kind != Tk::Name && t.kind != Tk::Sym
            || TAILS.contains(&s)
            || depth == 0
                && match s {
                    "then" => head == "if",
                    "do" | "in" => head == "for" || head == "while" && s == "do",
                    _ => false,
                };
        let boundary = depth == 0 && t.line_start && stmt_start.is_some() && open(prev) && !tail;
        if boundary {
            let start = stmt_start.unwrap();
            out.push((lead.unwrap_or(start), start, cut.unwrap_or(k)));
            stmt_start = None;
            lead = cut;
        }
        cut = None;
        if stmt_start.is_none() {
            stmt_start = Some(k);
        }
        match (t.kind, s) {
            (Tk::Sym, "(" | "{" | "[") => depth += 1,
            (Tk::Sym, ")" | "}" | "]") => depth -= 1,
            (Tk::Name, w) if OPENERS.contains(&w) => depth += 1,
            (Tk::Name, w) if CLOSERS.contains(&w) => depth -= 1,
            (Tk::Name, "elseif") => depth -= 1,
            _ => {}
        }
        prev = Some(s);
    }
    if let Some(s) = stmt_start {
        let mut end = toks.len();
        while end > s && toks[end - 1].kind == Tk::Comment {
            end -= 1;
        }
        out.push((lead.unwrap_or(s), s, end));
    }
    out
}

pub(crate) fn decode_string(raw: &str) -> Option<String> {
    // Lua treats each CR, LF, CRLF or LFCR in the source as a single newline.
    let normalized;
    let raw = if raw.contains('\r') {
        let mut out = String::with_capacity(raw.len());
        let mut chars = raw.chars().peekable();
        while let Some(c) = chars.next() {
            if matches!(c, '\r' | '\n') {
                chars.next_if(|&d| matches!(d, '\r' | '\n') && c != d);
                out.push('\n');
            } else {
                out.push(c);
            }
        }
        normalized = out;
        &normalized
    } else {
        raw
    };
    let b = raw.as_bytes();
    if let Some(level) = long_level(b, 0) {
        let bracket = level + 2;
        if raw.len() < 2 * bracket || !raw.ends_with(&format!("]{}]", "=".repeat(level))) {
            return None;
        }
        let body = &raw[bracket..raw.len() - bracket];
        return Some(body.strip_prefix('\n').unwrap_or(body).to_string());
    }
    let q = raw.chars().next()?;
    let inner = raw.strip_prefix(q)?.strip_suffix(q)?;
    let mut out = String::new();
    let mut it = inner.chars().peekable();
    while let Some(c) = it.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match it.next()? {
            'n' => out.push('\n'),
            't' => out.push('\t'),
            'r' => out.push('\r'),
            'a' => out.push('\x07'),
            'b' => out.push('\x08'),
            'f' => out.push('\x0c'),
            'v' => out.push('\x0b'),
            '\n' => out.push('\n'),
            'z' => {
                while it.peek().is_some_and(|c| c.is_whitespace()) {
                    it.next();
                }
            }
            'x' => {
                let h: String = [it.next()?, it.next()?].iter().collect();
                out.push(char::from(
                    u8::from_str_radix(&h, 16).ok().filter(u8::is_ascii)?,
                ));
            }
            'u' => {
                it.next();
                let mut h = String::new();
                for c in it.by_ref() {
                    if c == '}' {
                        break;
                    }
                    h.push(c);
                }
                out.push(char::from_u32(u32::from_str_radix(&h, 16).ok()?)?);
            }
            d if d.is_ascii_digit() => {
                let mut n = d.to_digit(10)?;
                for _ in 0..2 {
                    match it.peek().and_then(|c| c.to_digit(10)) {
                        Some(x) => {
                            n = n * 10 + x;
                            it.next();
                        }
                        None => break,
                    }
                }
                out.push(char::from(u8::try_from(n).ok().filter(u8::is_ascii)?));
            }
            other => out.push(other),
        }
    }
    Some(out)
}

/// A string, number or boolean literal, possibly negated; `None` for anything else.
/// Hex numbers count only with `hex`, since workflows keep them as written code.
pub(crate) fn scalar(src: &str, toks: &[&Tok], hex: bool) -> Option<JV> {
    let num = |s: &str| match s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")) {
        Some(h) => i64::from_str_radix(h, 16)
            .ok()
            .filter(|_| hex)
            .map(JV::from),
        None => s.parse::<i64>().map(JV::from).ok().or_else(|| {
            s.parse::<f64>()
                .ok()
                .filter(|f| f.is_finite())
                .map(|f| json!(f))
        }),
    };
    match toks {
        [t] => match (t.kind, text(src, t)) {
            (Tk::Str, s) => decode_string(s).map(JV::String),
            (Tk::Num, s) => num(s),
            (Tk::Name, "true") => Some(JV::Bool(true)),
            (Tk::Name, "false") => Some(JV::Bool(false)),
            _ => None,
        },
        [m, t] if text(src, m) == "-" && t.kind == Tk::Num => match num(text(src, t))? {
            JV::Number(n) if n.is_i64() => n.as_i64().and_then(i64::checked_neg).map(JV::from),
            JV::Number(n) => n.as_f64().map(|f| json!(-f)),
            _ => None,
        },
        _ => None,
    }
}

fn literal(src: &str, toks: &[Tok]) -> Option<JV> {
    let toks: Vec<&Tok> = toks.iter().filter(|t| t.kind != Tk::Comment).collect();
    match toks.as_slice() {
        [open, .., close] if text(src, open) == "{" && text(src, close) == "}" => {
            let owned: Vec<Tok> = toks.iter().map(|t| (*t).clone()).collect();
            let fields = fields(src, &owned[1..owned.len() - 1]);
            let mut arr = Vec::new();
            let mut map = Map::new();
            for f in fields {
                let v = f.value?;
                match f.key {
                    Some(k) => {
                        map.insert(k, v);
                    }
                    None => arr.push(v),
                }
            }
            match (arr.is_empty(), map.is_empty()) {
                (_, true) => Some(JV::Array(arr)),
                (true, false) => Some(JV::Object(map)),
                _ => None,
            }
        }
        t => scalar(src, t, false),
    }
}

pub(crate) fn comment_lines(src: &str) -> Vec<std::ops::Range<usize>> {
    let bom = if src.starts_with('\u{feff}') { 3 } else { 0 };
    lex(src)
        .into_iter()
        .filter(|t| t.kind == Tk::Comment && t.line_start)
        .map(|t| {
            let start = src[..t.start].rfind('\n').map_or(bom, |i| i + 1);
            let end = t.end + usize::from(src.as_bytes().get(t.end) == Some(&b'\n'));
            start..end
        })
        .collect()
}

pub(crate) fn continues_rhs(tail: &str) -> bool {
    let tail = tail.trim_start();
    if tail.is_empty()
        || tail.as_bytes()[0].is_ascii_alphabetic()
            && !tail.starts_with("and")
            && !tail.starts_with("or")
    {
        return false;
    }
    lex(tail)
        .iter()
        .find(|t| t.kind != Tk::Comment)
        .is_some_and(|t| {
            t.kind == Tk::Str
                || matches!(
                    text(tail, t),
                    ".." | "+"
                        | "-"
                        | "*"
                        | "/"
                        | "//"
                        | "%"
                        | "^"
                        | "&"
                        | "|"
                        | "~"
                        | "<<"
                        | ">>"
                        | "and"
                        | "or"
                        | "=="
                        | "~="
                        | "<"
                        | ">"
                        | "<="
                        | ">="
                        | "."
                        | "["
                        | ":"
                        | "("
                        | "{"
                )
        })
}

/// The editable value of a standalone literal assignment, excluding its trailing comment.
pub(crate) fn literal_rhs(src: &str) -> Option<(std::ops::Range<usize>, JV)> {
    let mut toks = lex(src);
    if toks.last().is_some_and(|t| t.kind == Tk::Comment) {
        toks.pop();
    }
    if toks.last().is_some_and(|t| text(src, t) == ";") {
        toks.pop();
    }
    let span = toks.first()?.start..toks.last()?.end;
    Some((span, literal(src, &toks)?))
}

struct Field {
    span: Option<std::ops::Range<usize>>,
    key: Option<String>,
    value: Option<JV>,
    code: String,
}

pub(crate) fn returned_literals(src: &str) -> Option<Map<String, JV>> {
    let mut toks = lex(src);
    toks.retain(|t| t.kind != Tk::Comment);
    if toks.last().is_some_and(|t| text(src, t) == ";") {
        toks.pop();
    }
    let close = toks.len().checked_sub(1)?;
    if text(src, &toks[close]) != "}" {
        return None;
    }
    let mut depth = 0;
    for (i, tok) in toks.iter().enumerate().rev() {
        match (tok.kind, text(src, tok)) {
            (Tk::Sym, "}") => depth += 1,
            (Tk::Sym, "{") => {
                depth -= 1;
                if depth == 0 {
                    let before = toks.get(i.checked_sub(1)?)?;
                    if before.kind != Tk::Name || text(src, before) != "return" {
                        return None;
                    }
                    return Some(
                        fields(src, &toks[i + 1..close])
                            .into_iter()
                            .filter_map(|f| Some((f.key?, f.value.unwrap_or_default())))
                            .collect(),
                    );
                }
            }
            _ => {}
        }
    }
    None
}

fn fields(src: &str, toks: &[Tok]) -> Vec<Field> {
    let mut parts: Vec<&[Tok]> = Vec::new();
    let mut depth = 0i32;
    let mut start = 0;
    for (k, t) in toks.iter().enumerate() {
        match (t.kind, text(src, t)) {
            (Tk::Sym, "(" | "{" | "[") => depth += 1,
            (Tk::Sym, ")" | "}" | "]") => depth -= 1,
            (Tk::Name, w) if OPENERS.contains(&w) => depth += 1,
            (Tk::Name, w) if CLOSERS.contains(&w) => depth -= 1,
            (Tk::Name, "elseif") => depth -= 1,
            (Tk::Sym, "," | ";") if depth == 0 => {
                parts.push(&toks[start..k]);
                start = k + 1;
            }
            _ => {}
        }
    }
    if start < toks.len() {
        parts.push(&toks[start..]);
    }
    parts
        .into_iter()
        .filter(|p| p.iter().any(|t| t.kind != Tk::Comment))
        .map(|p| {
            let sig: Vec<&Tok> = p.iter().filter(|t| t.kind != Tk::Comment).collect();
            let (key, body) =
                if sig.len() > 2 && sig[0].kind == Tk::Name && text(src, sig[1]) == "=" {
                    let at = p.iter().position(|t| std::ptr::eq(t, sig[2])).unwrap();
                    (Some(text(src, sig[0]).to_string()), &p[at..])
                } else if sig.len() > 4
                    && text(src, sig[0]) == "["
                    && sig[1].kind == Tk::Str
                    && text(src, sig[2]) == "]"
                    && text(src, sig[3]) == "="
                {
                    let at = p.iter().position(|t| std::ptr::eq(t, sig[4])).unwrap();
                    (decode_string(text(src, sig[1])), &p[at..])
                } else {
                    (None, p)
                };
            let first = body.iter().find(|t| t.kind != Tk::Comment);
            let last = body.iter().rev().find(|t| t.kind != Tk::Comment);
            let code = match (first, last) {
                (Some(a), Some(b)) => src[a.start..b.end].to_string(),
                _ => String::new(),
            };
            Field {
                span: first.zip(last).map(|(a, b)| a.start..b.end),
                key,
                value: literal(src, body),
                code,
            }
        })
        .collect()
}

fn field_json(f: &Field) -> JV {
    let mut o = Map::new();
    if let Some(k) = &f.key {
        o.insert("key".into(), JV::String(k.clone()));
    }
    match &f.value {
        Some(v) => o.insert("value".into(), v.clone()),
        None => o.insert("code".into(), JV::String(f.code.clone())),
    };
    JV::Object(o)
}

fn call_table<'a>(src: &str, toks: &'a [Tok]) -> Option<&'a [Tok]> {
    let sig: Vec<usize> = (0..toks.len())
        .filter(|&i| toks[i].kind != Tk::Comment)
        .collect();
    let first = *sig.first()?;
    let last = *sig.last()?;
    let mut depth = 0;
    for &i in &sig {
        match text(src, &toks[i]) {
            "{" | "(" | "[" => depth += 1,
            "}" | ")" | "]" => depth -= 1,
            _ => {}
        }
        if depth <= 0 && i != last {
            return None;
        }
    }
    if depth != 0 {
        return None;
    }
    match (text(src, &toks[first]), text(src, &toks[last])) {
        ("{", "}") => Some(&toks[first + 1..last]),
        ("(", ")") => {
            let inner = &toks[first + 1..last];
            let s: Vec<&Tok> = inner.iter().filter(|t| t.kind != Tk::Comment).collect();
            match (s.first(), s.last()) {
                (Some(a), Some(b)) if text(src, a) == "{" && text(src, b) == "}" => {
                    call_table(src, inner)
                }
                (None, None) => Some(&inner[0..0]),
                _ => None,
            }
        }
        _ => None,
    }
}

pub fn edit_meta(src: &str, key: &str, value: &JV) -> Result<String, String> {
    let value = match (key, value) {
        ("name" | "icon", JV::String(s)) => lua_string(s),
        ("disabled", JV::Bool(v)) => v.to_string(),
        _ => return Err("Choose a workflow name, icon or enabled state.".into()),
    };
    let err = format!("Edit the workflow’s {key} in Lua.");
    let graph = parse(src);
    let toks = lex(src);
    let mut patch = None;
    for (_, a, b) in statements(src, &toks) {
        let body = &toks[a..b];
        let sig: Vec<&Tok> = body.iter().filter(|t| t.kind != Tk::Comment).collect();
        let mut names = sig.iter().map(|t| text(src, t));
        let head = [
            "local",
            graph["var"].as_str().unwrap_or("f"),
            "=",
            graph["module"].as_str().unwrap_or("flow"),
            ".",
            "new",
        ];
        if !head.iter().all(|part| names.next() == Some(*part)) {
            continue;
        }
        if patch.is_some() {
            return Err(err);
        }
        let args = sig.get(6).ok_or(&err)?;
        let at = body
            .iter()
            .position(|t| std::ptr::eq(t, *args))
            .ok_or(&err)?;
        let inner = call_table(src, &body[at..]).ok_or(&err)?;
        let open = sig
            .iter()
            .skip(6)
            .find(|t| text(src, t) == "{")
            .ok_or(&err)?;
        let mut target = None;
        for field in fields(src, inner) {
            let name = field.key.ok_or(&err)?;
            if name == key {
                if target.is_some() || field.value.is_none() {
                    return Err(err);
                }
                target = field.span;
            }
        }
        patch = Some(match target {
            Some(span) => (span, value.clone()),
            None => (open.end..open.end, format!(" {key} = {value},")),
        });
    }
    let (range, replacement) = patch.ok_or(err)?;
    let mut out = src.to_owned();
    out.replace_range(range, &replacement);
    Ok(out)
}

fn layout_comment<'a>(src: &str, toks: &'a [Tok]) -> Option<&'a Tok> {
    toks.iter()
        .rev()
        .take_while(|t| t.kind == Tk::Comment)
        .find(|t| {
            text(src, t)
                .strip_prefix("--[[ zwei:layout")
                .is_some_and(|tail| tail.starts_with(char::is_whitespace))
        })
}

type Span = std::ops::Range<usize>;
type Edge = (String, String, String);

#[derive(PartialEq, Eq)]
enum Part {
    Require,
    Ctor,
    Node(usize),
    Wire(Vec<Edge>),
    Return,
    Code(usize),
}

/// A top-level statement: its leading comments start at `lead`, its code spans `start..end`.
struct Stmt {
    part: Part,
    lead: usize,
    start: usize,
    end: usize,
}

/// Where a node's name, argument table and argument values sit in the source.
struct NodeAt {
    id: Span,
    table: Span,
    args: Vec<Span>,
}

/// A parsed file: the graph plus the source spans that let edits patch it in place.
struct Doc {
    graph: JV,
    stmts: Vec<Stmt>,
    nodes: Vec<NodeAt>,
    meta: Vec<(String, Span)>,
    meta_table: Option<Span>,
    layout: Option<Span>,
}

/// The `{…}` (or `()`) of a call's single table argument, and the tokens inside it.
fn call_args<'a>(src: &str, toks: &'a [Tok]) -> Option<(Span, &'a [Tok])> {
    let inner = call_table(src, toks)?;
    let base = toks.as_ptr() as usize;
    let at = (inner.as_ptr() as usize - base) / std::mem::size_of::<Tok>();
    let open = toks.get(at.checked_sub(1)?)?;
    let close = toks.get(at + inner.len())?;
    Some((open.start..close.end, inner))
}

fn scan(src: &str) -> Doc {
    let toks = lex(src);
    let mut d = Doc {
        graph: JV::Null,
        stmts: Vec::new(),
        nodes: Vec::new(),
        meta: Vec::new(),
        meta_table: None,
        layout: layout_comment(src, &toks).map(|t| t.start..t.end),
    };
    let mut nodes = Vec::new();
    let mut wires = Vec::new();
    let mut code: Vec<JV> = Vec::new();
    let mut meta = JV::Object(Map::new());
    let mut computed_meta = false;
    let mut has_constructor = false;
    let mut flow_var = "f".to_string();
    let mut module_var = "flow".to_string();
    let mut pending: Vec<usize> = Vec::new();
    for (lead, s, e) in statements(src, &toks) {
        let body = &toks[s..e];
        let mut sig: Vec<&Tok> = body.iter().filter(|t| t.kind != Tk::Comment).collect();
        if sig.len() > 1 && sig.last().is_some_and(|t| text(src, t) == ";") {
            sig.pop();
        }
        let words: Vec<&str> = sig.iter().map(|t| text(src, t)).collect();
        let leading: Vec<String> = toks[lead..s]
            .iter()
            .map(|t| text(src, t).to_string())
            .collect();
        let raw = src[toks[lead].start..toks[e - 1].end].to_string();
        let mut stmt = |part| {
            d.stmts.push(Stmt {
                part,
                lead: toks[lead].start,
                start: toks[s].start,
                end: toks[e - 1].end,
            })
        };
        let w = |i: usize| words.get(i).copied().unwrap_or("");
        let at = |i: usize| {
            sig.get(i)
                .and_then(|t| body.iter().position(|b| std::ptr::eq(b, *t)))
        };
        let upto = |i: usize| at(i).map_or(body, |k| &body[..=k]);
        let last = sig.len().saturating_sub(1);
        let require = match words.as_slice() {
            ["local", name, "=", "require", path]
            | ["local", name, "=", "require", "(", path, ")"]
                if ident(name) =>
            {
                decode_string(path).as_deref() == Some("zwei.flow")
            }
            _ => false,
        };
        if require {
            module_var = w(1).to_string();
            stmt(Part::Require);
            continue;
        }
        if w(0) == "local" && w(2) == "=" && w(3) == module_var && w(4) == "." && w(5) == "new" {
            computed_meta |= has_constructor;
            has_constructor = true;
            flow_var = w(1).to_string();
            let args = at(6).and_then(|k| call_args(src, &upto(last)[k..]));
            if let Some((span, inner)) = args {
                let mut m = Map::new();
                d.meta.clear();
                for f in fields(src, inner) {
                    computed_meta |= f.key.is_none() || f.value.is_none();
                    if let (Some(k), Some(v), Some(sp)) = (f.key, f.value, f.span) {
                        d.meta.push((k.clone(), sp));
                        computed_meta |= m.insert(k, v).is_some();
                    }
                }
                d.meta_table = Some(span);
                meta = JV::Object(m);
            } else {
                computed_meta = true;
            }
            stmt(Part::Ctor);
            continue;
        }
        if w(0) == "return" && w(1) == flow_var && words.len() == 2 {
            stmt(Part::Return);
            continue;
        }
        if w(0) == "local"
            && w(2) == "="
            && w(3) == flow_var
            && w(4) == ":"
            && ident(w(1))
            && ident(w(5))
            && sig.len() > 6
        {
            let found = if sig.len() == 7 && sig[6].kind == Tk::Str {
                decode_string(w(6)).map(|v| {
                    let sp = sig[6].start..sig[6].end;
                    (json!([{ "value": v }]), sp.clone(), vec![sp])
                })
            } else {
                at(6)
                    .and_then(|k| call_args(src, &upto(last)[k..]))
                    .map(|(span, inner)| {
                        let fs = fields(src, inner);
                        let spans = fs.iter().filter_map(|f| f.span.clone()).collect();
                        (JV::Array(fs.iter().map(field_json).collect()), span, spans)
                    })
            };
            if let Some((args, table, spans)) = found {
                for i in pending.drain(..) {
                    code[i]["before"] = json!(w(1));
                }
                d.nodes.push(NodeAt {
                    id: sig[1].start..sig[1].end,
                    table,
                    args: spans,
                });
                stmt(Part::Node(nodes.len()));
                nodes.push(json!({ "id": w(1), "kind": w(5), "args": args, "comment": leading.join("\n") }));
                continue;
            }
        }
        if w(0) == flow_var
            && w(1) == ":"
            && w(2) == "wire"
            && w(3) == "("
            && words.last() == Some(&")")
        {
            let inner = &sig[4..sig.len() - 1];
            let mut chain: Vec<(String, String)> = Vec::new();
            let mut ok = true;
            for part in inner.split(|t| text(src, t) == ",") {
                let p: Vec<&str> = part.iter().map(|t| text(src, t)).collect();
                match p.as_slice() {
                    [id] if ident(id) => chain.push((id.to_string(), "out".into())),
                    [id, ".", port] if ident(id) && ident(port) => {
                        chain.push((id.to_string(), port.to_string()));
                    }
                    [id, "[", port, "]"] if ident(id) && part[2].kind == Tk::Str => {
                        if let Some(port) = decode_string(port) {
                            chain.push((id.to_string(), port))
                        } else {
                            ok = false;
                        }
                    }
                    _ => ok = false,
                }
            }
            if ok && chain.len() >= 2 {
                let mut edges = Vec::new();
                for pair in chain.windows(2) {
                    wires.push(json!({ "from": pair[0].0, "port": pair[0].1, "to": pair[1].0 }));
                    edges.push((pair[0].0.clone(), pair[0].1.clone(), pair[1].0.clone()));
                }
                stmt(Part::Wire(edges));
                continue;
            }
        }
        if !nodes.is_empty()
            || !pending.is_empty()
            || code.iter().any(|c| c.get("before").is_some())
        {
            pending.push(code.len());
        }
        stmt(Part::Code(code.len()));
        code.push(json!({ "code": raw }));
    }
    let mut positions = Map::new();
    let mut shapes = Vec::new();
    let layout = d.layout.clone().map_or("", |sp| {
        src[sp]
            .trim_start_matches("--[[ zwei:layout")
            .trim_end_matches("]]")
    });
    for line in layout.lines() {
        if let Some((node, port, rest)) = line.strip_prefix("wire ").and_then(layout_wire) {
            let mut rest = rest.split_whitespace();
            let to = rest.next().unwrap_or("");
            let nums: Vec<f64> = rest.filter_map(|s| s.parse().ok()).collect();
            shapes.push(json!({ "from": node, "port": port, "to": to, "tension": nums.first().copied().unwrap_or(1.0),
                                 "points": nums.get(1..).unwrap_or(&[]).chunks(2).filter(|c| c.len() == 2).map(|c| json!([c[0], c[1]])).collect::<Vec<_>>() }));
            continue;
        }
        let parts: Vec<&str> = line.split_whitespace().collect();
        if let [id, x, y, ..] = parts.as_slice() {
            if let (Ok(x), Ok(y)) = (x.parse::<f64>(), y.parse::<f64>()) {
                positions.insert(id.to_string(), json!([x, y]));
            }
        }
    }
    for n in nodes.iter_mut() {
        if let Some(p) = positions.get(n["id"].as_str().unwrap_or("")) {
            n["pos"] = p.clone();
        }
    }
    for w in wires.iter_mut() {
        if let Some(s) = shapes
            .iter()
            .find(|s| s["from"] == w["from"] && s["port"] == w["port"] && s["to"] == w["to"])
        {
            w["tension"] = s["tension"].clone();
            w["points"] = s["points"].clone();
        }
    }
    for i in pending {
        code[i]["before"] = json!("");
    }
    d.graph = json!({ "meta": meta, "computedMeta": computed_meta || !has_constructor, "module": module_var, "var": flow_var, "nodes": nodes, "wires": wires, "code": code });
    d
}

/// `node.port rest` from a layout `wire` line; the port is bare or a quoted Lua string.
fn layout_wire(line: &str) -> Option<(&str, String, &str)> {
    let line = line.trim_start();
    let end = line
        .find(|c: char| c == '.' || c.is_whitespace())
        .unwrap_or(line.len());
    let (node, tail) = line.split_at(end);
    let Some(tail) = tail.strip_prefix('.') else {
        return Some((node, "out".into(), tail));
    };
    if tail.starts_with('"') {
        let t = lex(tail).into_iter().next().filter(|t| t.kind == Tk::Str)?;
        return Some((node, decode_string(&tail[..t.end])?, &tail[t.end..]));
    }
    let end = tail.find(char::is_whitespace).unwrap_or(tail.len());
    Some((node, tail[..end].to_string(), &tail[end..]))
}

/// A wire port as written in the layout comment: bare when it is a plain word, else quoted with `]` escaped.
fn layout_port(p: &str) -> String {
    let plain = !p.is_empty()
        && !p.starts_with('"')
        && !p
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || c == ']');
    if plain {
        p.to_string()
    } else {
        lua_string(p).replace(']', "\\093")
    }
}

pub fn parse(src: &str) -> JV {
    scan(src).graph
}

fn design_node(graph: &JV) -> Result<Option<&JV>, String> {
    let mut forms = graph["nodes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|n| n["kind"] == "designer_form");
    let Some(node) = forms.next() else {
        return Ok(None);
    };
    if forms.next().is_some() {
        return Err("Use one Designed Form per workflow.".into());
    }
    let mut args = node["args"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|a| a["key"] == "design");
    if let Some(arg) = args.next() {
        if arg.get("value").is_none() || args.next().is_some() {
            return Err(
                "Edit this form in Lua. Use a single literal design table for visual editing."
                    .into(),
            );
        }
        return Ok(Some(&arg["value"]));
    }
    Ok(Some(&JV::Null))
}

pub fn design(src: &str) -> Result<Option<JV>, String> {
    Ok(design_node(&parse(src))?.cloned())
}

pub fn set_design(src: &str, tree: &JV) -> Result<String, String> {
    let mut g = parse(src);
    design_node(&g)?;
    let node = g["nodes"]
        .as_array_mut()
        .and_then(|ns| ns.iter_mut().find(|n| n["kind"] == "designer_form"))
        .ok_or("Add a Designed Form block to this workflow first.")?;
    let arg = json!({ "key": "design", "value": tree });
    match node["args"].as_array_mut() {
        Some(args) => match args.iter_mut().find(|a| a["key"] == "design") {
            Some(a) => *a = arg,
            None => args.push(arg),
        },
        None => node["args"] = json!([arg]),
    }
    render_edit(&g, Some(src))
}

const KEYWORDS: &[&str] = &[
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in",
    "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
];

pub fn ident(s: &str) -> bool {
    !s.is_empty()
        && !s.starts_with(|c: char| c.is_ascii_digit())
        && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
        && !KEYWORDS.contains(&s)
}

fn long_ok(s: &str) -> bool {
    s.trim().contains('\n')
        && !s.contains("]]")
        && !s.ends_with(']')
        && !s.chars().any(|c| c.is_control() && c != '\n' && c != '\t')
}

fn value(out: &mut String, v: &JV, depth: usize) {
    match v {
        JV::String(s) if long_ok(s) => {
            out.push_str("[[\n");
            out.push_str(s);
            out.push_str("]]");
        }
        JV::String(s) => out.push_str(&lua_string(s)),
        JV::Array(a) if a.is_empty() => out.push_str("{}"),
        JV::Object(o) if o.is_empty() => out.push_str("{}"),
        JV::Object(o) if o.values().all(|v| !v.is_object() && !v.is_array()) => {
            let mut keys: Vec<&String> = o.keys().collect();
            keys.sort();
            let mut inline = String::from("{ ");
            for (i, k) in keys.iter().enumerate() {
                if i > 0 {
                    inline.push_str(", ");
                }
                inline.push_str(&key(k));
                inline.push_str(" = ");
                value(&mut inline, &o[*k], depth);
            }
            inline.push_str(" }");
            if inline.len() <= 64 && !inline.contains('\n') {
                out.push_str(&inline);
            } else {
                lua_value(out, v, depth);
            }
        }
        other => lua_value(out, other, depth),
    }
}

fn arg_value(out: &mut String, a: &JV, depth: usize) {
    match a.get("code").and_then(|c| c.as_str()) {
        Some(code) => out.push_str(code),
        None => value(out, a.get("value").unwrap_or(&JV::Null), depth),
    }
}

fn arg(out: &mut String, a: &JV, depth: usize) {
    if let Some(k) = a["key"].as_str() {
        out.push_str(&key(k));
        out.push_str(" = ");
    }
    arg_value(out, a, depth);
}

/// A node's argument table: inline when it fits in 100 columns after `head`, else one per line.
fn table(args: &[JV], head: usize) -> String {
    let mut inline = String::new();
    for (i, a) in args.iter().enumerate() {
        if i > 0 {
            inline.push_str(", ");
        }
        arg(&mut inline, a, 1);
    }
    if args.is_empty() {
        "{}".into()
    } else if !inline.contains('\n') && head + inline.len() + 4 <= 100 {
        format!("{{ {inline} }}")
    } else {
        let mut out = String::from("{\n");
        for a in args {
            out.push_str("  ");
            arg(&mut out, a, 1);
            out.push_str(",\n");
        }
        out.push('}');
        out
    }
}

fn node_line(var: &str, n: &JV) -> Result<String, String> {
    let (id, kind) = (
        n["id"].as_str().unwrap_or(""),
        n["kind"].as_str().unwrap_or(""),
    );
    if !ident(id) {
        return Err(bad_id(id));
    }
    if !ident(kind) {
        return Err(format!("Step `{id}` has no valid block kind."));
    }
    let mut out = String::new();
    if let Some(c) = n["comment"].as_str().filter(|c| !c.trim().is_empty()) {
        out.push_str(c.trim_end());
        out.push('\n');
    }
    let head = format!("local {id} = {var}:{kind} ");
    let empty = vec![];
    out.push_str(&head);
    out.push_str(&table(n["args"].as_array().unwrap_or(&empty), head.len()));
    Ok(out)
}

fn bad_id(id: &str) -> String {
    format!("Rename step `{id}`: use letters, digits and _, not starting with a digit or a Lua keyword.")
}

/// Metadata keys in file order, then name, icon and summary, then the rest alphabetically.
fn meta_order(m: &Map<String, JV>, prior: &[String]) -> Vec<String> {
    let rank = |k: &str| {
        ["name", "icon", "summary"]
            .iter()
            .position(|x| *x == k)
            .unwrap_or(3)
    };
    let mut rest: Vec<&String> = m.keys().filter(|k| !prior.contains(k)).collect();
    rest.sort_by(|a, b| rank(a).cmp(&rank(b)).then(a.cmp(b)));
    prior
        .iter()
        .filter(|k| m.contains_key(*k))
        .chain(rest)
        .cloned()
        .collect()
}

fn meta_table(m: &Map<String, JV>, order: &[String]) -> String {
    if m.is_empty() {
        return "{}".into();
    }
    let fields: Vec<String> = order
        .iter()
        .map(|k| {
            let mut s = format!("{} = ", key(k));
            value(&mut s, &m[k], 1);
            s
        })
        .collect();
    format!("{{ {} }}", fields.join(", "))
}

fn port(var: &str, p: &str) -> String {
    if p == "out" {
        var.to_string()
    } else if ident(p) {
        format!("{var}.{p}")
    } else {
        format!("{var}[{}]", lua_string(p))
    }
}

fn edges(g: &JV) -> Vec<Edge> {
    g["wires"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|w| {
            let s = |k: &str, d: &str| w[k].as_str().unwrap_or(d).to_string();
            (s("from", ""), s("port", "out"), s("to", ""))
        })
        .filter(|e| !e.0.is_empty() && !e.2.is_empty())
        .collect()
}

/// `f:wire(…)` lines, folding single-path runs into one chain.
fn chains(var: &str, edges: &[Edge]) -> Vec<String> {
    let mut lines = Vec::new();
    let mut edges = edges.iter().peekable();
    while let Some((from, output, to)) = edges.next() {
        let mut chain = vec![port(from, output), to.clone()];
        while let Some(next) = edges.next_if(|e| e.1 == "out" && chain.last() == Some(&e.0)) {
            chain.push(next.2.clone());
        }
        lines.push(format!("{var}:wire({})", chain.join(", ")));
    }
    lines
}

const COMPUTED: &str = "This workflow uses computed settings. Edit them in Lua.";

fn render_body(g: &JV) -> Result<String, String> {
    if !g.is_object() {
        return Err("Supply a workflow graph.".into());
    }
    if g["computedMeta"] == true {
        return Err(COMPUTED.into());
    }
    let var = g["var"].as_str().filter(|v| ident(v)).unwrap_or("f");
    let module = g["module"].as_str().filter(|v| ident(v)).unwrap_or("flow");
    let mut out = format!("local {module} = require \"zwei.flow\"\n");
    let empty_meta = Map::new();
    let m = g["meta"].as_object().unwrap_or(&empty_meta);
    out.push_str(&format!(
        "local {var} = {module}.new {}\n",
        meta_table(m, &meta_order(m, &[]))
    ));
    let empty_code = vec![];
    let codes = g["code"].as_array().unwrap_or(&empty_code);
    let ids: Vec<&str> = g["nodes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|n| n["id"].as_str())
        .collect();
    fn attached<'a>(c: &'a JV, ids: &[&str]) -> Option<&'a str> {
        c["before"].as_str().filter(|b| ids.contains(b))
    }
    let emit = |out: &mut String, c: &JV| {
        if let Some(code) = c["code"].as_str() {
            out.push('\n');
            out.push_str(code.trim_end());
            out.push('\n');
        }
    };
    for c in codes
        .iter()
        .filter(|c| attached(c, &ids).is_none() && c["before"].is_null())
    {
        emit(&mut out, c);
    }
    let empty = vec![];
    let nodes = g["nodes"].as_array().unwrap_or(&empty);
    if !nodes.is_empty() {
        out.push('\n');
    }
    for n in nodes {
        let line = node_line(var, n)?;
        let id = n["id"].as_str().unwrap_or("");
        let before: Vec<&JV> = codes
            .iter()
            .filter(|c| attached(c, &ids) == Some(id))
            .collect();
        if !before.is_empty() {
            for c in before {
                emit(&mut out, c);
            }
            out.push('\n');
        }
        out.push_str(&line);
        out.push('\n');
    }
    for c in codes
        .iter()
        .filter(|c| attached(c, &ids).is_none() && !c["before"].is_null())
    {
        emit(&mut out, c);
    }
    let lines = chains(var, &edges(g));
    if !lines.is_empty() {
        out.push('\n');
        out.push_str(&lines.join("\n"));
        out.push('\n');
    }
    out.push_str(&format!("\nreturn {var}\n"));
    Ok(out)
}

fn render_layout(g: &JV) -> String {
    let mut layout = Vec::new();
    for n in g["nodes"].as_array().into_iter().flatten() {
        if let (Some(id), Some(p)) = (n["id"].as_str(), n["pos"].as_array()) {
            if let (Some(x), Some(y)) = (
                p.first().and_then(|v| v.as_f64()),
                p.get(1).and_then(|v| v.as_f64()),
            ) {
                layout.push(format!("{id} {} {}", x.round(), y.round()));
            }
        }
    }
    for w in g["wires"].as_array().into_iter().flatten() {
        let pts = w["points"].as_array().filter(|p| !p.is_empty());
        let t = w["tension"].as_f64().filter(|t| (t - 1.0).abs() > 1e-3);
        if pts.is_none() && t.is_none() {
            continue;
        }
        let mut line = format!(
            "wire {}.{} {} {:.2}",
            w["from"].as_str().unwrap_or(""),
            layout_port(w["port"].as_str().unwrap_or("out")),
            w["to"].as_str().unwrap_or(""),
            t.unwrap_or(1.0)
        );
        for p in pts.into_iter().flatten() {
            if let (Some(x), Some(y)) = (p[0].as_f64(), p[1].as_f64()) {
                line.push_str(&format!(" {} {}", x.round(), y.round()));
            }
        }
        layout.push(line);
    }
    if layout.is_empty() {
        return String::new();
    }
    format!("--[[ zwei:layout\n{}\n]]", layout.join("\n"))
}

pub fn render(g: &JV) -> Result<String, String> {
    render_edit(g, None)
}

pub fn formatted(g: &JV) -> Result<String, String> {
    let out = render(g)?;
    if render(&parse(&out))? != out {
        return Err(
            "Workflow does not round-trip through the formatter. Edit its Lua source.".into(),
        );
    }
    Ok(out)
}

/// `formatted` for a file's source, refusing when the rewrite would lose one of its comments.
pub fn format(src: &str) -> Result<String, String> {
    let original = scan(src);
    let graph = &original.graph;
    if graph["computedMeta"] == true {
        return Err(COMPUTED.into());
    }
    let equivalent = |source: &str| {
        let parsed = scan(source);
        let same_nodes = |a: &JV, b: &JV| {
            let (a, b) = (a.as_array().unwrap(), b.as_array().unwrap());
            a.len() == b.len()
                && a.iter()
                    .zip(b)
                    .all(|(a, b)| ["id", "kind", "args"].iter().all(|k| a[*k] == b[*k]))
        };
        original
            .stmts
            .iter()
            .map(|s| &s.part)
            .eq(parsed.stmts.iter().map(|s| &s.part))
            && ["var", "module", "meta", "code"]
                .iter()
                .all(|k| graph[*k] == parsed.graph[*k])
            && same_nodes(&graph["nodes"], &parsed.graph["nodes"])
    };
    let table_call = |k: usize| !src[original.nodes[k].table.clone()].starts_with(['"', '\'', '[']);
    let out = match formatted(graph) {
        Ok(out)
            if !src.starts_with(['\u{feff}', '#'])
                && (0..original.nodes.len()).all(table_call)
                && equivalent(&out) =>
        {
            out
        }
        _ => {
            let var = graph["var"].as_str().unwrap_or("f");
            let mut edits = Vec::new();
            for stmt in &original.stmts {
                if let Part::Node(k) = stmt.part {
                    if table_call(k) {
                        let line = node_line(var, &graph["nodes"][k])?;
                        edits.push((stmt.lead..stmt.end, line));
                    }
                }
            }
            if let Some(span) = &original.layout {
                edits.push((span.clone(), render_layout(graph)));
            }
            let out = patch(src, 0, edits);
            if !equivalent(&out) {
                return Err("Formatting would change the workflow's Lua. Edit it in Lua.".into());
            }
            out
        }
    };
    let code = out.strip_prefix('\u{feff}').unwrap_or(&out);
    let code = if code.starts_with("#!") {
        code.find('\n').map_or("", |i| &code[i..])
    } else {
        code
    };
    mlua::Lua::new()
        .load(code)
        .into_function()
        .map_err(|e| e.to_string())?;
    let lost = lex(src)
        .into_iter()
        .filter(|t| t.kind == Tk::Comment)
        .map(|t| src[t.start..t.end].trim_end())
        .find(|c| !c.contains("zwei:layout") && !c.contains("zwei:designer") && !out.contains(c));
    match lost {
        Some(c) => Err(format!(
            "Formatting would drop the comment `{}`. Move it or remove it, then format again.",
            c.lines().next().unwrap_or(c)
        )),
        None => Ok(out),
    }
}

/// Node and wire counts, and the file's problem if any; `fmt` names the formatter in the hint.
pub fn lint(src: &str, fmt: &str) -> (usize, usize, Option<String>) {
    let g = parse(src);
    let count = |k: &str| g[k].as_array().map_or(0, |a| a.len());
    let problem = match render_edit(&g, Some(src)) {
        Err(e) => Some(e),
        Ok(out) if out != src => Some(format!(
            "the workflow editor cannot keep this file as written; run {fmt}"
        )),
        Ok(_) if g["computedMeta"] == true => None,
        Ok(_) => formatted(&g).err(),
    };
    (count("nodes"), count("wires"), problem)
}

fn newlines(s: &str) -> usize {
    s.matches('\n').count()
}

fn patch(src: &str, base: usize, mut edits: Vec<(Span, String)>) -> String {
    edits.sort_by_key(|e| std::cmp::Reverse(e.0.start));
    let mut out = src.to_string();
    for (sp, s) in edits {
        out.replace_range(sp.start - base..sp.end - base, &s);
    }
    out
}

/// One kept node statement, patched where the graph changed it.
fn node_edit(
    src: &str,
    st: &Stmt,
    at: &NodeAt,
    old: &JV,
    new: &JV,
    var: &str,
) -> Result<String, String> {
    if old["kind"] != new["kind"] {
        return node_line(var, new);
    }
    let mut edits = Vec::new();
    if old["id"] != new["id"] {
        let id = new["id"].as_str().unwrap_or("");
        if !ident(id) {
            return Err(bad_id(id));
        }
        edits.push((at.id.clone(), id.to_string()));
    }
    let comment = |n: &JV| n["comment"].as_str().unwrap_or("").trim_end().to_string();
    if comment(old) != comment(new) {
        let c = comment(new);
        edits.push((
            st.lead..st.start,
            if c.trim().is_empty() { c } else { c + "\n" },
        ));
    }
    let empty = vec![];
    let (oa, na) = (
        old["args"].as_array().unwrap_or(&empty),
        new["args"].as_array().unwrap_or(&empty),
    );
    if oa != na {
        let aligned = oa.len() == na.len()
            && at.args.len() == oa.len()
            && oa.iter().zip(na).all(|(a, b)| a["key"] == b["key"]);
        if aligned {
            for ((a, b), sp) in oa.iter().zip(na).zip(&at.args) {
                if a != b {
                    let mut s = String::new();
                    arg_value(&mut s, b, 1);
                    edits.push((sp.clone(), s));
                }
            }
        } else {
            let head = at.table.start - src[..at.table.start].rfind('\n').map_or(0, |i| i + 1);
            edits.push((at.table.clone(), table(na, head)));
        }
    }
    Ok(patch(&src[st.lead..st.end], st.lead, edits))
}

/// Rewrites references to renamed node locals in Lua `code`. Fails when the code
/// declares one of the names itself or already uses a new name, since a rewrite could change its meaning.
fn rename_refs(code: &str, map: &[(String, String)]) -> Result<String, String> {
    if map.is_empty() {
        return Ok(code.to_string());
    }
    let toks = lex(code);
    let sig: Vec<&Tok> = toks.iter().filter(|t| t.kind != Tk::Comment).collect();
    let to = |s: &str| map.iter().find(|(o, _)| o == s).map(|(_, n)| n.clone());
    let refuse = |s: &str| {
        let (a, b) = map
            .iter()
            .find(|(o, n)| o == s || n == s)
            .cloned()
            .unwrap_or_default();
        Err(format!(
            "Cannot rename `{a}` to `{b}`: the workflow’s Lua code declares or uses `{s}`. Rename it in the Lua source."
        ))
    };
    let (mut edits, mut depth, mut decl, mut last_name) = (Vec::new(), 0i32, false, false);
    for (i, t) in sig.iter().enumerate() {
        let s = text(code, t);
        let name = t.kind == Tk::Name && ident(s);
        if decl && (name && last_name || matches!(s, "=" | "in" | ")")) {
            decl = false;
        }
        match (t.kind, s) {
            (Tk::Sym, "{") => depth += 1,
            (Tk::Sym, "}") => depth -= 1,
            (Tk::Name, "local" | "for" | "function") => decl = true,
            _ => {}
        }
        last_name = name;
        if !name || to(s).is_none() && !map.iter().any(|(_, n)| n == s) {
            continue;
        }
        let prev = i.checked_sub(1).map_or("", |j| text(code, sig[j]));
        let next = sig.get(i + 1).map_or("", |n| text(code, n));
        let key = depth > 0 && next == "=" && matches!(prev, "{" | "," | ";");
        if matches!(prev, "." | ":" | "::") || key {
            continue;
        }
        match to(s) {
            Some(n) if !decl => edits.push((t.start..t.end, n)),
            _ => return refuse(s),
        }
    }
    Ok(patch(code, 0, edits))
}

/// Applies a graph to the source it came from, keeping every untouched statement,
/// comment and blank line as written. `None` means the file lacks the flow skeleton.
fn merge(g: &JV, src: &str) -> Option<Result<String, String>> {
    let d = scan(src);
    let old = &d.graph;
    let has = |f: fn(&Part) -> bool| d.stmts.iter().any(|s| f(&s.part));
    if !has(|p| matches!(p, Part::Ctor)) || !has(|p| matches!(p, Part::Return)) {
        return None;
    }
    let var = old["var"].as_str().unwrap_or("f");
    if g["var"].as_str().unwrap_or("f") != var
        || g["module"].as_str().unwrap_or("flow") != old["module"].as_str().unwrap_or("flow")
    {
        return None;
    }
    let empty = vec![];
    let on = old["nodes"].as_array().unwrap_or(&empty);
    let nn = g["nodes"].as_array().unwrap_or(&empty);
    let mut to_new: Vec<Option<usize>> = vec![None; on.len()];
    let mut taken = vec![false; nn.len()];
    for (i, o) in on.iter().enumerate() {
        if let Some(j) = nn.iter().position(|n| n["id"] == o["id"]) {
            if !taken[j] {
                to_new[i] = Some(j);
                taken[j] = true;
            }
        }
    }
    for i in 0..on.len().min(nn.len()) {
        if to_new[i].is_none()
            && !taken[i]
            && nn[i]["kind"] == on[i]["kind"]
            && !on.iter().any(|o| o["id"] == nn[i]["id"])
        {
            to_new[i] = Some(i);
            taken[i] = true;
        }
    }
    let renames: Vec<(String, String)> = on
        .iter()
        .zip(&to_new)
        .filter_map(|(o, j)| {
            let (a, b) = (o["id"].as_str()?, nn[(*j)?]["id"].as_str()?);
            (a != b).then(|| (a.to_string(), b.to_string()))
        })
        .collect();
    let mut nn = nn.clone();
    for n in nn.iter_mut() {
        for a in n["args"].as_array_mut().into_iter().flatten() {
            if let Some(c) = a["code"].as_str() {
                match rename_refs(c, &renames) {
                    Ok(c) => a["code"] = JV::String(c),
                    Err(e) => return Some(Err(e)),
                }
            }
        }
    }
    let nn = &nn;
    let renamed = |id: &str| -> String {
        on.iter()
            .position(|o| o["id"] == id)
            .and_then(|k| to_new[k])
            .and_then(|j| nn[j]["id"].as_str())
            .unwrap_or(id)
            .to_string()
    };
    let mut old_wires = HashMap::<Edge, VecDeque<usize>>::new();
    let mut old_sites = Vec::new();
    let mut declared = HashMap::new();
    let (mut node_anchor, mut wire_anchor, mut first_tail) = (None, None, None);
    for (i, st) in d.stmts.iter().enumerate() {
        match &st.part {
            Part::Node(k) => {
                if let Some(j) = to_new[*k] {
                    declared.insert(nn[j]["id"].as_str().unwrap_or(""), i * 2 + 1);
                    node_anchor = Some(i);
                }
            }
            Part::Wire(edges) => {
                first_tail.get_or_insert(i);
                wire_anchor.get_or_insert(i * 2);
                for (from, port, to) in edges {
                    old_sites.push(i * 2);
                    old_wires
                        .entry((renamed(from), port.clone(), renamed(to)))
                        .or_default()
                        .push_back(i * 2);
                }
            }
            Part::Return => {
                first_tail.get_or_insert(i);
            }
            _ => {}
        }
    }
    let anchor = node_anchor.unwrap_or_else(|| {
        (0..first_tail.unwrap_or(d.stmts.len()))
            .rev()
            .find(|&i| match d.stmts[i].part {
                Part::Node(k) => to_new[k].is_some(),
                Part::Code(k) => g["code"]
                    .as_array()
                    .is_some_and(|codes| codes.iter().any(|c| c["code"] == old["code"][k]["code"])),
                _ => true,
            })
            .unwrap_or(0)
    });
    for (j, n) in nn.iter().enumerate() {
        if !taken[j] {
            declared.insert(n["id"].as_str().unwrap_or(""), anchor * 2 + 1);
        }
    }

    let mut want: Vec<_> = edges(g)
        .into_iter()
        .map(|edge| {
            let was = old_wires.get_mut(&edge).and_then(VecDeque::pop_front);
            (edge, was, was)
        })
        .collect();
    let mut next = None;
    for (_, was, near) in want.iter_mut().rev() {
        next = was.or(next);
        *near = next;
    }
    let mut wires = vec![Vec::new(); d.stmts.len() * 2];
    let mut last = 0;
    for (ordinal, (edge, was, near)) in want.into_iter().enumerate() {
        let floor = if was.is_some() {
            0
        } else {
            declared
                .get(edge.0.as_str())
                .copied()
                .unwrap_or(0)
                .max(declared.get(edge.2.as_str()).copied().unwrap_or(0))
        };
        let old_slot = old_sites
            .get(ordinal)
            .copied()
            .filter(|&slot| near.is_none_or(|n| slot <= n));
        let site = was
            .or(old_slot)
            .or(near)
            .or(wire_anchor)
            .unwrap_or(anchor * 2 + 1)
            .max(last)
            .max(floor);
        if let Some(was) = was.filter(|&was| was < site) {
            if d.stmts[was / 2 + 1..=site / 2]
                .iter()
                .any(|st| matches!(st.part, Part::Code(_)))
            {
                return Some(Err(
                    "Changing these connections would move a wire across Lua code. Edit it in Lua."
                        .into(),
                ));
            }
        }
        wires[site].push(edge);
        last = site;
    }
    let mut codes: Vec<Option<&str>> = g["code"]
        .as_array()
        .unwrap_or(&empty)
        .iter()
        .map(|c| c["code"].as_str())
        .collect();
    let old_codes = old["code"].as_array().unwrap_or(&empty);
    let mut acts: Vec<Option<String>> = Vec::new();
    for (i, st) in d.stmts.iter().enumerate() {
        let verbatim = || Some(src[st.lead..st.end].to_string());
        let act = match &st.part {
            Part::Require | Part::Return => verbatim(),
            Part::Ctor => {
                let empty_meta = Map::new();
                let om = old["meta"].as_object().unwrap_or(&empty_meta);
                let nm = g["meta"].as_object().unwrap_or(&empty_meta);
                if om == nm {
                    verbatim()
                } else if old["computedMeta"] == true || d.meta_table.is_none() {
                    return Some(Err(COMPUTED.into()));
                } else {
                    let prior: Vec<String> = d.meta.iter().map(|m| m.0.clone()).collect();
                    let edits = if om.len() == nm.len() && om.keys().all(|k| nm.contains_key(k)) {
                        d.meta
                            .iter()
                            .filter(|(k, _)| om[k] != nm[k])
                            .map(|(k, sp)| {
                                let mut s = String::new();
                                value(&mut s, &nm[k], 1);
                                (sp.clone(), s)
                            })
                            .collect()
                    } else {
                        let t = d.meta_table.clone().unwrap();
                        vec![(t, meta_table(nm, &meta_order(nm, &prior)))]
                    };
                    Some(patch(&src[st.lead..st.end], st.lead, edits))
                }
            }
            Part::Node(k) => match to_new[*k] {
                None => None,
                Some(j) => match node_edit(src, st, &d.nodes[*k], &on[*k], &nn[j], var) {
                    Ok(s) => Some(s),
                    Err(e) => return Some(Err(e)),
                },
            },
            Part::Wire(old_es) => {
                let es = &wires[i * 2];
                if es == old_es {
                    verbatim()
                } else {
                    (!es.is_empty())
                        .then(|| src[st.lead..st.start].to_string() + &chains(var, es).join("\n"))
                }
            }
            Part::Code(k) => {
                let raw = old_codes[*k]["code"].as_str();
                match codes.iter().position(|c| *c == raw) {
                    Some(j) => {
                        codes[j] = None;
                        match rename_refs(&src[st.lead..st.end], &renames) {
                            Ok(c) => Some(c),
                            Err(e) => return Some(Err(e)),
                        }
                    }
                    None => None,
                }
            }
        };
        if matches!(st.part, Part::Wire(_) | Part::Ctor | Part::Node(_))
            && (act.is_some() || matches!(st.part, Part::Wire(_)))
        {
            let before = &src[st.start..st.end];
            let after = act.as_deref().unwrap_or_default();
            if before.contains("--") && !after.ends_with(before) {
                let comments = |s: &str| {
                    lex(s)
                        .into_iter()
                        .filter(|t| t.kind == Tk::Comment)
                        .map(|t| text(s, &t).trim_end().to_string())
                        .collect::<Vec<_>>()
                };
                let mut kept = comments(after);
                for comment in comments(before) {
                    let Some(i) = kept.iter().position(|c| c == &comment) else {
                        return Some(Err(
                            "This edit would remove a comment. Move it in Lua first.".into(),
                        ));
                    };
                    kept.swap_remove(i);
                }
            }
        }
        acts.push(act);
    }
    let mut after = vec![String::new(); d.stmts.len()];
    for c in codes.into_iter().flatten() {
        match rename_refs(c.trim_end(), &renames) {
            Ok(c) => after[anchor].push_str(&format!("\n\n{c}")),
            Err(e) => return Some(Err(e)),
        }
    }
    let mut fresh = Vec::new();
    for (j, n) in nn.iter().enumerate() {
        if !taken[j] {
            match node_line(var, n) {
                Ok(line) => fresh.push(line),
                Err(e) => return Some(Err(e)),
            }
        }
    }
    if !fresh.is_empty() {
        after[anchor].push_str(if node_anchor.is_some() { "\n" } else { "\n\n" });
        after[anchor].push_str(&fresh.join("\n"));
    }
    for (i, es) in wires.iter().skip(1).step_by(2).enumerate() {
        if !es.is_empty() {
            after[i].push_str(if wire_anchor.is_some() { "\n" } else { "\n\n" });
            after[i].push_str(&chains(var, es).join("\n"));
        }
    }
    let gap = |i: usize| -> &str {
        let from = if i == 0 { 0 } else { d.stmts[i - 1].end };
        &src[from..d.stmts[i].lead]
    };
    let mut out = String::new();
    let mut skip = vec![false; d.stmts.len() + 1];
    let mut i = 0;
    while i < d.stmts.len() {
        if acts[i].is_none() {
            let j = (i..d.stmts.len())
                .find(|&j| acts[j].is_some())
                .unwrap_or(d.stmts.len());
            if j < d.stmts.len() && newlines(gap(i)) >= newlines(gap(j)) {
                out.push_str(gap(i));
                skip[j] = true;
            }
            i = j;
            continue;
        }
        if !skip[i] {
            out.push_str(gap(i));
        }
        out.push_str(acts[i].as_deref().unwrap_or(""));
        out.push_str(&after[i]);
        i += 1;
    }
    let mut tail = src[d.stmts.last().map_or(0, |s| s.end)..].to_string();
    let base = src.len() - tail.len();
    let layout = render_layout(g);
    match d.layout {
        Some(sp) if sp.start >= base && layout.is_empty() => {
            let head = tail[..sp.start - base].trim_end().len();
            tail.replace_range(head..sp.end - base, "");
        }
        Some(sp) if sp.start >= base => tail.replace_range(sp.start - base..sp.end - base, &layout),
        _ if !layout.is_empty() => {
            let head = tail.trim_end().len();
            tail.truncate(head);
            tail.push_str(&format!("\n\n{layout}\n"));
        }
        _ => {}
    }
    out.push_str(&tail);
    Some(Ok(out))
}

pub fn render_edit(g: &JV, original: Option<&str>) -> Result<String, String> {
    if !g.is_object() {
        return Err("Supply a workflow graph.".into());
    }
    if let Some(src) = original.filter(|src| !src.trim().is_empty()) {
        return merge(g, src).unwrap_or_else(|| {
            Err("This workflow's Lua structure cannot be safely edited as a graph.".into())
        });
    }
    let mut out = render_body(g)?;
    let layout = render_layout(g);
    if !layout.is_empty() {
        out.push('\n');
        out.push_str(&layout);
        out.push('\n');
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    const PREFIX: &str = "local flow = require 'zwei.flow'\nlocal f = flow.new {}\n";

    #[test]
    fn lua_line_endings() {
        let lua = mlua::Lua::new();
        for raw in ["[[\r\na\r\nb]]", "[=[\n\ra\rb\r\n\r]=]", "\"a\\\r\nb\""] {
            let value: String = lua.load(raw).eval().unwrap();
            assert_eq!(decode_string(raw).unwrap(), value);
        }
    }

    #[test]
    fn graph_protects_comments_and_computed_forms() {
        let src = format!("{PREFIX}local a = f:command {{ -- title\n 'A' }}\nreturn f\n");
        let mut graph = parse(&src);
        graph["nodes"][0]["args"]
            .as_array_mut()
            .unwrap()
            .push(json!({"key":"alias","value":"go"}));
        assert!(render_edit(&graph, Some(&src)).is_err());
        let src = format!("{PREFIX}local a = f:designer_form {{design=make()}}\nreturn f\n");
        assert!(set_design(&src, &json!({})).is_err());
        let src = format!(
            "{PREFIX}local note = 'zwei:designer v1'\nlocal a = f:designer_form {{}}\nreturn f\n"
        );
        assert!(set_design(&src, &json!({}))
            .unwrap()
            .contains("local note = 'zwei:designer v1'"));
    }

    #[test]
    fn formatter_keeps_executable_statements_in_order() {
        let src = format!(
            "{PREFIX}\
            local a = f:lua {{}}\n\
            local b = f:lua {{}}\n\
            f:wire(a, b)\n\
            if #rawget(a, 'edges') == 0 then f:wire(a, b) end\n\
            local c = f:lua {{value=5}}\n\
            return f\n"
        );
        let out = format(&src).unwrap();
        assert!(out.contains("f:wire(a, b)\nif #rawget"));
        assert!(out.contains("local c = f:lua { value = 5 }"));
        assert_eq!(format(&out).unwrap(), out);
    }

    #[test]
    fn formatter_preserves_connection_order_when_combining_wires() {
        let src = format!(
            "{PREFIX}\
            local a = f:lua {{}}\n\
            local b = f:lua {{}}\n\
            local c = f:lua {{}}\n\
            local d = f:lua {{}}\n\
            f:wire(a, b)\n\
            f:wire(a, c)\n\
            f:wire(b, d)\n\
            return f\n"
        );
        assert_eq!(parse(&format(&src).unwrap())["wires"], parse(&src)["wires"]);
    }

    #[test]
    fn new_wire_waits_for_later_declarations() {
        let src = format!(
            "{PREFIX}\
            local a = f:lua {{}}\n\
            local b = f:lua {{}}\n\
            f:wire(a, b)\n\
            local c = f:lua {{}}\n\
            return f\n"
        );
        let mut graph = parse(&src);
        graph["nodes"]
            .as_array_mut()
            .unwrap()
            .push(json!({"id": "d", "kind": "lua"}));
        graph["wires"]
            .as_array_mut()
            .unwrap()
            .push(json!({"from": "c", "port": "out", "to": "d"}));
        let out = render_edit(&graph, Some(&src)).unwrap();
        assert!(out.contains("f:wire(a, b)\nlocal c"));
        assert!(out.contains("local d = f:lua {}\nf:wire(c, d)\nreturn f"));
        assert_eq!(parse(&out)["wires"], graph["wires"]);
    }

    #[test]
    fn editing_one_wire_keeps_fanout_order() {
        let src = format!(
            "{PREFIX}\
            local a = f:lua {{}}\n\
            local b = f:lua {{}}\n\
            local c = f:lua {{}}\n\
            local d = f:lua {{}}\n\
            f:wire(a, b)\n\
            f:wire(a, c)\n\
            return f\n"
        );
        let mut graph = parse(&src);
        graph["wires"][0]["to"] = json!("d");
        let out = render_edit(&graph, Some(&src)).unwrap();
        assert_eq!(parse(&out)["wires"], graph["wires"]);
    }
}
