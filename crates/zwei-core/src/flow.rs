//! Flow files: Lua that builds a node graph. Parsing projects a file onto a
//! graph; rendering writes a graph back as formatted Lua. Statements that are
//! not nodes or wires are kept verbatim as code.
use crate::options::{lua_string, lua_value};
use serde_json::{json, Map, Value as JV};

#[derive(Clone, Copy, PartialEq, Debug)]
enum Tk {
    Name,
    Num,
    Str,
    Comment,
    Sym,
}

#[derive(Clone, Debug)]
struct Tok {
    kind: Tk,
    start: usize,
    end: usize,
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

fn lex(src: &str) -> Vec<Tok> {
    let b = src.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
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

/// Split into top-level statements; each keeps its leading comments.
fn statements(src: &str, toks: &[Tok]) -> Vec<(usize, usize, usize)> {
    let mut out = Vec::new();
    let mut depth: i32 = 0;
    let mut stmt_start: Option<usize> = None;
    let mut lead: Option<usize> = None;
    let mut prev: Option<&str> = None;
    for (k, t) in toks.iter().enumerate() {
        if t.kind == Tk::Comment {
            if depth == 0 && t.line_start {
                if let Some(start) =
                    stmt_start.filter(|_| !prev.is_some_and(|p| CONTINUES.contains(&p)))
                {
                    out.push((lead.unwrap_or(start), start, k));
                    stmt_start = None;
                    lead = None;
                }
                if stmt_start.is_none() && lead.is_none() {
                    lead = Some(k);
                }
            }
            continue;
        }
        let s = text(src, t);
        let boundary = depth == 0
            && t.line_start
            && stmt_start.is_some()
            && !prev.is_some_and(|p| CONTINUES.contains(&p));
        if boundary {
            out.push((lead.unwrap_or(stmt_start.unwrap()), stmt_start.unwrap(), k));
            stmt_start = None;
            lead = None;
        }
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

fn decode_string(raw: &str) -> Option<String> {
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
                out.push(u8::from_str_radix(&h, 16).ok()? as char);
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
                out.push(char::from_u32(n)?);
            }
            other => out.push(other),
        }
    }
    Some(out)
}

/// A literal value, or `None` if the expression is code.
fn literal(src: &str, toks: &[Tok]) -> Option<JV> {
    let toks: Vec<&Tok> = toks.iter().filter(|t| t.kind != Tk::Comment).collect();
    match toks.as_slice() {
        [t] => match (t.kind, text(src, t)) {
            (Tk::Str, s) => decode_string(s).map(JV::String),
            (Tk::Num, s) => s
                .parse::<i64>()
                .map(JV::from)
                .ok()
                .or_else(|| s.parse::<f64>().ok().map(|f| json!(f))),
            (Tk::Name, "true") => Some(JV::Bool(true)),
            (Tk::Name, "false") => Some(JV::Bool(false)),
            _ => None,
        },
        [m, t] if text(src, m) == "-" && t.kind == Tk::Num => literal(src, &[(*t).clone()])
            .and_then(|v| v.as_f64())
            .map(|f| {
                if f.fract() == 0.0 {
                    JV::from(-(f as i64))
                } else {
                    json!(-f)
                }
            }),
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
        _ => None,
    }
}

pub(crate) fn comment_lines(src: &str) -> Vec<std::ops::Range<usize>> {
    let body = src.strip_prefix('\u{feff}').unwrap_or(src);
    let bom = src.len() - body.len();
    lex(body)
        .into_iter()
        .filter(|t| t.kind == Tk::Comment && t.line_start)
        .map(|t| {
            let start = body[..t.start].rfind('\n').map_or(0, |i| i + 1);
            let end = t.end + usize::from(body.as_bytes().get(t.end) == Some(&b'\n'));
            bom + start..bom + end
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

pub fn parse(src: &str) -> JV {
    let toks = lex(src);
    let mut nodes = Vec::new();
    let mut wires = Vec::new();
    let mut code: Vec<JV> = Vec::new();
    let mut meta = JV::Object(Map::new());
    let mut computed_meta = false;
    let mut has_constructor = false;
    let mut layout = String::new();
    let mut flow_var = "f".to_string();
    let mut module_var = "flow".to_string();
    let mut pending: Vec<usize> = Vec::new();
    if let Some(t) = layout_comment(src, &toks) {
        layout = text(src, t)
            .trim_start_matches("--[[ zwei:layout")
            .trim_end_matches("]]")
            .trim()
            .to_string();
    }
    for (lead, s, e) in statements(src, &toks) {
        let body = &toks[s..e];
        let sig: Vec<&Tok> = body.iter().filter(|t| t.kind != Tk::Comment).collect();
        let words: Vec<&str> = sig.iter().map(|t| text(src, t)).collect();
        let leading: Vec<String> = toks[lead..s]
            .iter()
            .map(|t| text(src, t).to_string())
            .collect();
        let raw = src[toks[lead].start..toks[e - 1].end].to_string();
        let w = |i: usize| words.get(i).copied().unwrap_or("");
        if w(0) == "local"
            && w(2) == "="
            && w(3) == "require"
            && words.iter().any(|t| t.contains("zwei.flow"))
        {
            module_var = w(1).to_string();
            continue;
        }
        if w(0) == "local" && w(2) == "=" && w(3) == module_var && w(4) == "." && w(5) == "new" {
            computed_meta |= has_constructor;
            has_constructor = true;
            flow_var = w(1).to_string();
            let at = body
                .iter()
                .position(|t| std::ptr::eq(t, sig[6.min(sig.len() - 1)]))
                .unwrap_or(0);
            if let Some(inner) = call_table(src, &body[at..]) {
                let mut m = Map::new();
                for f in fields(src, inner) {
                    computed_meta |= f.key.is_none() || f.value.is_none();
                    if let (Some(k), Some(v)) = (f.key, f.value) {
                        m.insert(k, v);
                    }
                }
                meta = JV::Object(m);
            } else {
                computed_meta = true;
            }
            continue;
        }
        if w(0) == "return" && w(1) == flow_var && words.len() == 2 {
            continue;
        }
        if w(0) == "local" && w(2) == "=" && w(3) == flow_var && w(4) == ":" && sig.len() > 6 {
            let at = body.iter().position(|t| std::ptr::eq(t, sig[6])).unwrap();
            if let Some(inner) = call_table(src, &body[at..]) {
                let args: Vec<JV> = fields(src, inner).iter().map(field_json).collect();
                for i in pending.drain(..) {
                    code[i]["before"] = json!(w(1));
                }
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
                    [id] => chain.push((id.to_string(), "out".into())),
                    [id, ".", port] => chain.push((id.to_string(), port.to_string())),
                    [id, "[", port, "]"] if part[2].kind == Tk::Str => {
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
                for pair in chain.windows(2) {
                    wires.push(json!({ "from": pair[0].0, "port": pair[0].1, "to": pair[1].0 }));
                }
                continue;
            }
        }
        if !nodes.is_empty()
            || !pending.is_empty()
            || code.iter().any(|c| c.get("before").is_some())
        {
            pending.push(code.len());
        }
        code.push(json!({ "code": raw }));
    }
    let mut positions = Map::new();
    let mut shapes = Vec::new();
    for line in layout.lines() {
        let parts: Vec<&str> = line.split_whitespace().collect();
        match parts.as_slice() {
            ["wire", from, to, rest @ ..] => {
                let (node, port) = from.split_once('.').unwrap_or((from, "out"));
                let nums: Vec<f64> = rest.iter().filter_map(|s| s.parse().ok()).collect();
                shapes.push(json!({ "from": node, "port": port, "to": to, "tension": nums.first().copied().unwrap_or(1.0),
                                     "points": nums.get(1..).unwrap_or(&[]).chunks(2).filter(|c| c.len() == 2).map(|c| json!([c[0], c[1]])).collect::<Vec<_>>() }));
            }
            [id, x, y, ..] => {
                if let (Ok(x), Ok(y)) = (x.parse::<f64>(), y.parse::<f64>()) {
                    positions.insert(id.to_string(), json!([x, y]));
                }
            }
            _ => {}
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
    json!({ "meta": meta, "computedMeta": computed_meta || !has_constructor, "module": module_var, "var": flow_var, "nodes": nodes, "wires": wires, "code": code })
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

fn value(out: &mut String, v: &JV, depth: usize) {
    match v {
        JV::String(s) if s.trim().contains('\n') && !s.contains("]]") && !s.ends_with(']') => {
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
                inline.push_str(&if ident(k) {
                    k.to_string()
                } else {
                    format!("[{}]", lua_string(k))
                });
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

fn arg(out: &mut String, a: &JV, depth: usize) {
    if let Some(k) = a["key"].as_str() {
        if ident(k) {
            out.push_str(k);
        } else {
            out.push_str(&format!("[{}]", lua_string(k)));
        }
        out.push_str(" = ");
    }
    match a.get("code").and_then(|c| c.as_str()) {
        Some(code) => out.push_str(code),
        None => value(out, a.get("value").unwrap_or(&JV::Null), depth),
    }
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

fn render_body(g: &JV) -> Result<String, String> {
    if !g.is_object() {
        return Err("Supply a workflow graph.".into());
    }
    if g["computedMeta"] == true {
        return Err("This workflow uses computed settings. Edit its graph in Lua.".into());
    }
    let var = g["var"].as_str().filter(|v| ident(v)).unwrap_or("f");
    let module = g["module"].as_str().filter(|v| ident(v)).unwrap_or("flow");
    let mut out = format!("local {module} = require \"zwei.flow\"\n");
    let mut meta = String::from("{");
    if let Some(m) = g["meta"].as_object() {
        let mut first = true;
        for (k, v) in m {
            meta.push_str(if first { " " } else { ", " });
            first = false;
            meta.push_str(&if ident(k) {
                k.clone()
            } else {
                format!("[{}]", lua_string(k))
            });
            meta.push_str(" = ");
            value(&mut meta, v, 1);
        }
        if !first {
            meta.push(' ');
        }
    }
    meta.push('}');
    out.push_str(&format!("local {var} = {module}.new {meta}\n"));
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
        let (Some(id), Some(kind)) = (n["id"].as_str(), n["kind"].as_str()) else {
            continue;
        };
        if !ident(id) || !ident(kind) {
            continue;
        }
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
        if let Some(c) = n["comment"].as_str().filter(|c| !c.trim().is_empty()) {
            out.push_str(c.trim_end());
            out.push('\n');
        }
        let args = n["args"].as_array().unwrap_or(&empty);
        let mut inline = String::new();
        for (i, a) in args.iter().enumerate() {
            if i > 0 {
                inline.push_str(", ");
            }
            arg(&mut inline, a, 1);
        }
        let head = format!("local {id} = {var}:{kind} ");
        if args.is_empty() {
            out.push_str(&format!("{head}{{}}\n"));
        } else if !inline.contains('\n') && head.len() + inline.len() + 4 <= 100 {
            out.push_str(&format!("{head}{{ {inline} }}\n"));
        } else {
            out.push_str(&head);
            out.push_str("{\n");
            for a in args {
                out.push_str("  ");
                arg(&mut out, a, 1);
                out.push_str(",\n");
            }
            out.push_str("}\n");
        }
    }
    for c in codes
        .iter()
        .filter(|c| attached(c, &ids).is_none() && !c["before"].is_null())
    {
        emit(&mut out, c);
    }
    let wires = g["wires"].as_array().unwrap_or(&empty);
    let mut used = vec![false; wires.len()];
    let edges: Vec<(&str, &str, &str)> = wires
        .iter()
        .map(|w| {
            (
                w["from"].as_str().unwrap_or(""),
                w["port"].as_str().unwrap_or("out"),
                w["to"].as_str().unwrap_or(""),
            )
        })
        .collect();
    let fanout = |n: &str, p: &str| edges.iter().filter(|e| e.0 == n && e.1 == p).count();
    let fanin = |n: &str| edges.iter().filter(|e| e.2 == n).count();
    let mut lines = Vec::new();
    for i in 0..edges.len() {
        if used[i] || edges[i].0.is_empty() || edges[i].2.is_empty() {
            continue;
        }
        used[i] = true;
        let mut chain = vec![port(edges[i].0, edges[i].1), edges[i].2.to_string()];
        let mut tail = edges[i].2;
        loop {
            let next =
                (0..edges.len()).find(|&j| !used[j] && edges[j].0 == tail && edges[j].1 == "out");
            match next {
                Some(j) if fanout(tail, "out") == 1 && fanin(edges[j].2) == 1 => {
                    used[j] = true;
                    chain.push(edges[j].2.to_string());
                    tail = edges[j].2;
                }
                _ => break,
            }
        }
        lines.push(format!("{var}:wire({})", chain.join(", ")));
    }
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
            w["port"].as_str().unwrap_or("out"),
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

/// Node and wire counts, and the file's problem if any; `fmt` names the formatter in the hint.
pub fn lint(src: &str, fmt: &str) -> (usize, usize, Option<String>) {
    let g = parse(src);
    let count = |k: &str| g[k].as_array().map_or(0, |a| a.len());
    let problem = match formatted(&g) {
        Err(e) => Some(e),
        Ok(out) if out != src => Some(format!("needs formatting; run {fmt}")),
        Ok(_) => None,
    };
    (count("nodes"), count("wires"), problem)
}

pub fn render_edit(g: &JV, original: Option<&str>) -> Result<String, String> {
    let mut out = render_body(g)?;
    let layout = render_layout(g);
    if let Some(src) = original {
        let old = render_body(&parse(src))?;
        if old == out {
            out = src.to_owned();
            if let Some(t) = layout_comment(src, &lex(src)) {
                out.replace_range(t.start..t.end, &layout);
                return Ok(out);
            }
        }
    }
    if !layout.is_empty() {
        if !out.ends_with('\n') {
            out.push('\n');
        }
        out.push('\n');
        out.push_str(&layout);
        out.push('\n');
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn layout_edits_preserve_hand_written_lua() {
        let body = "-- header\nlocal wf = require 'zwei.flow'\nlocal job = wf.new{}\nlocal a=job:command{'Test'}\nreturn job -- footer\n";
        let src = format!("{body}--[[ zwei:layout\na 2 3\n]]\n-- after layout\n");
        let mut graph = parse(&src);
        assert_eq!(graph["nodes"][0]["pos"], json!([2.0, 3.0]));
        graph["nodes"][0]["pos"] = json!([16, 24]);
        assert_eq!(
            render_edit(&graph, Some(&src)).unwrap(),
            src.replace("a 2 3", "a 16 24")
        );
        assert!(render_edit(&graph, Some(body)).unwrap().starts_with(body));
    }

    #[test]
    fn returned_literals_read_metadata_without_evaluation() {
        let src = r#"error("must not run"); return { name = "alias", title = "Fixture",
            setup = function() return { name = "nested" } end } -- trailing comment"#;
        let spec = returned_literals(src).unwrap();
        assert_eq!(spec["name"], "alias");
        assert_eq!(spec["title"], "Fixture");
        assert!(spec["setup"].is_null());
        let src = r#"return { name = "literal", name = get_name() }"#;
        assert!(returned_literals(src).unwrap()["name"].is_null());
        assert!(returned_literals("local spec = {}; return spec").is_none());
    }

    const SAMPLE: &str = r#"local flow = require "zwei.flow"
local f = flow.new { name = "Resize Images", icon = "photo" }

-- helpers stay as code
local function is_image(file)
  return file:match("%.png$") ~= nil
end

local hotkey = f:hotkey { "ctrl+alt+r" }
local files = f:selection { kind = "files" }
local images = f:filter { is_image }
-- make them small
local resize = f:shell { "sips -Z {width} {input}", width = 1024, each = true }
local done = f:notify { "Resized {count} images" }
local none = f:toast { "No images", kind = "warn" }

f:wire(hotkey, files, images, resize, done)
f:wire(images.no, none)

return f

--[[ zwei:layout
hotkey 40 120
files 240 120
wire images.no none 0.60 520 200
]]
"#;

    #[test]
    fn computed_constructors_never_render_as_enabled_workflows() {
        for settings in [
            "(settings)",
            "({ disabled = true } or {})",
            "{ disabled = enabled() }",
        ] {
            let src = format!("local lib = require 'zwei.flow'\nlocal settings = {{disabled=true}}\nlocal job = lib.new{settings}\nreturn job");
            let g = parse(&src);
            assert_eq!(g["computedMeta"], true, "{src}");
            assert!(render(&g).is_err());
        }
    }

    #[test]
    fn command_to_toast_round_trip_keeps_input_alias_and_disabled_flag() {
        let src = r#"local lib = require "zwei.flow"
local job = lib.new { name = "Say Hello", disabled = true }
local trigger = job:command { "Say Hello", alias = "hi" }
local toast = job:toast { "Hello from {input}" }
job:wire(trigger, toast)
return job"#;
        let g = parse(src);
        assert_eq!(g["computedMeta"], false);
        assert_eq!(
            g["nodes"][0]["args"][1],
            json!({"key":"alias","value":"hi"})
        );
        assert_eq!(g["nodes"][1]["args"][0]["value"], "Hello from {input}");
        let out = render(&g).unwrap();
        assert!(out.contains("job:wire(trigger, toast)"));
        assert_eq!(parse(&out), g);
    }

    #[test]
    fn round_trip() {
        let g = parse(SAMPLE);
        assert_eq!(g["meta"]["name"], "Resize Images");
        assert_eq!(g["nodes"].as_array().unwrap().len(), 6);
        assert_eq!(g["wires"].as_array().unwrap().len(), 5);
        assert_eq!(g["code"].as_array().unwrap().len(), 1);
        assert_eq!(g["nodes"][2]["args"][0]["code"], "is_image");
        assert_eq!(g["nodes"][3]["comment"], "-- make them small");
        assert_eq!(g["nodes"][0]["pos"], json!([40.0, 120.0]));
        let out = render(&g).unwrap();
        let again = parse(&out);
        assert_eq!(again["nodes"], g["nodes"]);
        assert_eq!(again["wires"], g["wires"]);
        assert_eq!(render(&again).unwrap(), out);
        assert!(out.contains("f:wire(hotkey, files, images, resize, done)"));
        assert!(out.contains("f:wire(images.no, none)"));
        assert!(out.contains("wire images.no none 0.60 520 200"));
    }

    const BLOCKS: &str = r#"local flow = require "zwei.flow"
local f = flow.new { name = "Blocks", icon = "square.grid.3x3" }

local start = f:start {}
local size = f:branch {
  cases = {
    { "big", "num and num > 100" },
    { "small", "num and num < 10" },
  },
}
local mode = f:switch { cases = { "light mode", "dark" }, on = "input.mode" }
local each = f:each { parallel = true }
local try = f:try {}
local api = f:http {
  "https://api.example.com/items",
  method = "POST",
  headers = { Accept = "application/json", ["X-Api-Key"] = "{var.key}" },
  json = true,
}
local join = f:join { "\n" }
local script = f:applescript {
  [[
on run argv
  return item 1 of argv
end run]],
  args = { "{input}" },
}
local pick = f:pick { "Choose", items = {} }
local play = f:action { zwei.kit.music.volume, level = 40 }
local fail = f:notify { "{input}", actions = { "Retry", "Ignore" } }
local sub = f:call { "sub", args = { suffix = "done" } }
local env = f:http {
  "https://example.com",
  headers = {
    Authorization = "Bearer {var.token}",
    ["User-Agent"] = "zwei-flow/1.0 (workflow runner)",
  },
}

f:wire(start, size, each, try, api, join)
f:wire(size.small, mode)
f:wire(mode["light mode"], script)
f:wire(mode.no, pick)
f:wire(each.done, play)
f:wire(try.err, fail)
f:wire(fail.Retry, try)

return f
"#;

    #[test]
    fn round_trip_blocks() {
        let g = parse(BLOCKS);
        assert_eq!(g["nodes"].as_array().unwrap().len(), 13);
        assert_eq!(
            g["nodes"][1]["args"][0]["value"][0],
            json!(["big", "num and num > 100"])
        );
        assert_eq!(g["nodes"][5]["args"][2]["value"]["X-Api-Key"], "{var.key}");
        assert_eq!(g["nodes"][6]["args"][0]["value"], "\n");
        assert_eq!(g["nodes"][8]["args"][1]["value"], json!([]));
        assert_eq!(g["nodes"][9]["args"][0]["code"], "zwei.kit.music.volume");
        assert!(g["wires"]
            .as_array()
            .unwrap()
            .iter()
            .any(|w| w["port"] == "light mode"));
        let out = render(&g).unwrap();
        assert!(out.contains("f:wire(start, size, each)\nf:wire(each, try, api, join)"));
        let again = parse(&out);
        assert_eq!(again, g);
        assert_eq!(render(&again).unwrap(), out);
    }
}
