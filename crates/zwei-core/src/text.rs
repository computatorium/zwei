//! Text operations shared by the launcher and background Lua workers.
use unicode_segmentation::UnicodeSegmentation;

fn format_json_text(s: &str, compact: bool) -> Result<String, &'static str> {
    serde_json::from_str::<serde::de::IgnoredAny>(s).map_err(|_| "Enter valid JSON")?;
    const MAX_DEPTH: usize = 64;
    let mut out = String::with_capacity(s.len());
    let (mut depth, mut previous) = (0, '\0');
    let (mut quoted, mut escaped) = (false, false);
    for ch in s.chars() {
        if quoted {
            out.push(ch);
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                quoted = false;
            }
            continue;
        }
        if matches!(ch, ' ' | '\t' | '\r' | '\n') {
            continue;
        }
        let opening = matches!(previous, '[' | '{');
        let closing = matches!(ch, ']' | '}');
        if closing {
            depth -= 1;
        }
        if !compact && (opening != closing || previous == ',') {
            out.push('\n');
            for _ in 0..depth {
                out.push_str("  ");
            }
        }
        match ch {
            '[' | '{' => {
                depth += 1;
                if depth > MAX_DEPTH {
                    return Err("JSON is nested more than 64 levels deep");
                }
            }
            '"' => quoted = true,
            _ => {}
        }
        out.push(ch);
        if !compact && ch == ':' {
            out.push(' ');
        }
        previous = ch;
    }
    Ok(out)
}

/// One-based Lua byte position in the original text for a precomputed lowercase query.
pub fn find_folded(text: &str, lower: &str) -> Option<usize> {
    if lower.is_empty() {
        return Some(1);
    }
    if text.is_ascii() {
        let at = if text.bytes().any(|b| b.is_ascii_uppercase()) {
            text.to_ascii_lowercase().find(lower)
        } else {
            text.find(lower)
        };
        return at.map(|i| i + 1);
    }
    let mut at = text.to_lowercase().find(lower)?;
    for (i, ch) in text.char_indices() {
        for folded in ch.to_lowercase() {
            if at == 0 {
                return Some(i + 1);
            }
            at -= folded.len_utf8();
        }
    }
    None
}

pub fn transform(op: &str, s: &str) -> Result<String, &'static str> {
    Ok(match op {
        "upper" => s.to_uppercase(),
        "lower" => s.to_lowercase(),
        "slug" => {
            let mut out = String::with_capacity(s.len());
            let mut dash = false;
            for g in s.graphemes(true) {
                if g.starts_with(char::is_alphanumeric) {
                    if dash {
                        out.push('-');
                        dash = false;
                    }
                    out.extend(g.chars().flat_map(char::to_lowercase));
                } else {
                    dash = !out.is_empty();
                }
            }
            out
        }
        "title" => {
            let mut out = String::with_capacity(s.len());
            let mut separator = false;
            for (n, part) in s.split(['_', '-']).enumerate() {
                if n != 0 && !separator {
                    out.push(' ');
                    separator = true;
                }
                if part.is_empty() {
                    continue;
                }
                separator = false;
                for word in part.split_word_bounds() {
                    if let Some((i, ch)) = word.char_indices().find(|(_, ch)| ch.is_alphabetic()) {
                        out.push_str(&word[..i]);
                        out.extend(ch.to_uppercase());
                        out.push_str(&word[i + ch.len_utf8()..]);
                    } else {
                        out.push_str(word);
                    }
                }
            }
            out
        }
        "reverse" => s.graphemes(true).rev().collect(),
        "chars" => s.graphemes(true).count().to_string(),
        "count" => {
            let chars = s.graphemes(true).count();
            let words = s.split_whitespace().count();
            let lines = s.bytes().filter(|&b| b == b'\n').count() + 1;
            let plural = |n| if n == 1 { "" } else { "s" };
            format!(
                "{chars} character{} · {words} word{} · {lines} line{}",
                plural(chars),
                plural(words),
                plural(lines)
            )
        }
        "json" | "minify" => format_json_text(s, op == "minify")?,
        _ => return Err("Unknown text operation"),
    })
}

const BASE64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn encode(bytes: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let a = chunk[0] as usize;
        let b = chunk.get(1).copied().unwrap_or(0) as usize;
        let c = chunk.get(2).copied().unwrap_or(0) as usize;
        out.extend([
            BASE64[a >> 2],
            BASE64[(a & 3) << 4 | b >> 4],
            if chunk.len() > 1 {
                BASE64[(b & 15) << 2 | c >> 6]
            } else {
                b'='
            },
            if chunk.len() > 2 {
                BASE64[c & 63]
            } else {
                b'='
            },
        ]);
    }
    out
}

/// Accept URL-safe and unpadded input as zwei.str.unb64 has always done.
pub fn decode(bytes: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len() / 4 * 3);
    let (mut buffer, mut bits) = (0u16, 0);
    for &ch in bytes {
        let next = match ch {
            b'A'..=b'Z' => ch - b'A',
            b'a'..=b'z' => ch - b'a' + 26,
            b'0'..=b'9' => ch - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => continue,
        };
        buffer = buffer << 6 | u16::from(next);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
        }
    }
    out
}

#[cfg(target_vendor = "apple")]
pub fn sha256(bytes: &[u8]) -> Option<[u8; 32]> {
    unsafe extern "C" {
        fn CC_SHA256(data: *const u8, len: u32, digest: *mut u8) -> *mut u8;
    }
    let len = u32::try_from(bytes.len()).ok()?;
    let mut digest = [0; 32];
    // SAFETY: CommonCrypto reads len bytes and writes one 32-byte SHA-256 digest.
    let p = unsafe { CC_SHA256(bytes.as_ptr(), len, digest.as_mut_ptr()) };
    (!p.is_null()).then_some(digest)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn slug_preserves_letters_and_combining_marks() {
        assert_eq!(
            transform("slug", "  ¡FÉLIZ! 東京 / CAFE\u{301}…").unwrap(),
            "féliz-東京-cafe\u{301}"
        );
        assert_eq!(
            transform("slug", "some__new.words!").unwrap(),
            "some-new-words"
        );
    }

    #[test]
    fn folded_hits_point_into_the_original_utf8() {
        assert_eq!(find_folded("Σİx CAFE Tokyo", "cafe"), Some(7));
        assert_eq!(find_folded("K💡SÜẞ", "süß"), Some(8));
        assert_eq!(find_folded("one ClIp", "clip"), Some(5));
        assert_eq!(find_folded("hello there", "there"), Some(7));
        assert_eq!(find_folded("白い猫", "白い犬"), None);
    }

    #[test]
    fn base64_bytes_and_padding() {
        for (input, expected) in [("", ""), ("f", "Zg=="), ("fo", "Zm8="), ("foo", "Zm9v")] {
            assert_eq!(encode(input.as_bytes()), expected.as_bytes());
        }
        assert_eq!(decode(b" -_8\n"), [251, 255]);
        let input = (0..=255).collect::<Vec<u8>>();
        for size in 0..=256 {
            assert_eq!(decode(&encode(&input[..size])), &input[..size]);
        }
    }

    #[test]
    fn json_preserves_duplicate_keys_and_string_contents() {
        let value = r#"{ "n": 12345678901234567890, "n" : " a, b: \"c\" " }"#;
        let pretty = transform("json", value).unwrap();
        assert_eq!(
            transform("minify", &pretty).unwrap(),
            r#"{"n":12345678901234567890,"n":" a, b: \"c\" "}"#
        );
    }
}
