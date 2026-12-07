/// Canonical chord: `ctrl+alt+shift+cmd+key`, lowercase.
pub fn normalize(k: &str) -> String {
    let (mut ctrl, mut alt, mut shift, mut cmd) = (false, false, false, false);
    let mut key = String::new();
    let mut spaced = String::with_capacity(k.len() + 8);
    for c in k.chars() {
        if "⌘⌥⌃⇧".contains(c) {
            spaced.push('+');
            spaced.push(c);
            spaced.push('+');
        } else {
            spaced.push(c);
        }
    }
    let trailing_plus = (k.ends_with("++") || k == "+") && !k.is_empty();
    for part in spaced.split('+').map(str::trim).filter(|p| !p.is_empty()) {
        match part.to_lowercase().as_str() {
            "ctrl" | "control" | "⌃" => ctrl = true,
            "alt" | "opt" | "option" | "⌥" => alt = true,
            "shift" | "⇧" => shift = true,
            "cmd" | "command" | "super" | "⌘" => cmd = true,
            "hyper" => (ctrl, alt, shift, cmd) = (true, true, true, true),
            "return" | "↵" | "⏎" | "↩" => key = "enter".into(),
            "esc" => key = "escape".into(),
            "del" | "backspace" | "⌫" => key = "delete".into(),
            "spc" => key = "space".into(),
            other => key = other.to_string(),
        }
    }
    if trailing_plus && key.is_empty() {
        key.push('+');
    }
    let mut out = String::new();
    for (on, name) in [(ctrl, "ctrl"), (alt, "alt"), (shift, "shift"), (cmd, "cmd")] {
        if on {
            out.push_str(name);
            out.push('+');
        }
    }
    out.push_str(&key);
    out
}

#[cfg(test)]
mod tests {
    use super::normalize;

    #[test]
    fn chords() {
        assert_eq!(normalize("Cmd+Shift+K"), "shift+cmd+k");
        assert_eq!(normalize("⌘K"), "cmd+k");
        assert_eq!(normalize("⌃⌥P"), "ctrl+alt+p");
        assert_eq!(normalize("cmd++"), "cmd++");
        assert_eq!(normalize("hyper+space"), "ctrl+alt+shift+cmd+space");
        assert_eq!(normalize("opt+return"), "alt+enter");
        assert_eq!(normalize(""), "");
    }
}
