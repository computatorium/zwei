use mlua::{Lua, Result, Table, Value as LV};
use serde_json::{Map, Number, Value as JV};
use std::ffi::c_void;

struct Walk {
    path: Vec<*const c_void>,
    budget: u32,
}

pub fn to_json(v: &LV) -> JV {
    walk(
        v,
        &mut Walk {
            path: Vec::new(),
            budget: 200_000,
        },
    )
}

fn walk(v: &LV, w: &mut Walk) -> JV {
    match v {
        LV::Boolean(b) => JV::Bool(*b),
        LV::Integer(i) => JV::from(*i),
        LV::Number(n) => {
            if n.fract() == 0.0 && n.abs() < 9.0e15 {
                JV::from(*n as i64)
            } else {
                Number::from_f64(*n).map(JV::Number).unwrap_or(JV::Null)
            }
        }
        LV::String(s) => JV::String(s.to_string_lossy()),
        LV::Table(t) => {
            let p = t.to_pointer();
            if w.budget == 0 || w.path.len() > 64 || w.path.contains(&p) {
                return JV::Null;
            }
            w.budget -= 1;
            w.path.push(p);
            let out = table(t, w);
            w.path.pop();
            out
        }
        _ => JV::Null,
    }
}

fn table(t: &Table, w: &mut Walk) -> JV {
    let len = t.raw_len();
    if len > 0 {
        let mut out = Vec::with_capacity(len);
        for i in 1..=len {
            out.push(walk(&t.raw_get(i).unwrap_or(LV::Nil), w));
        }
        return JV::Array(out);
    }
    if t.metatable()
        .and_then(|m| m.raw_get::<bool>("__array").ok())
        .unwrap_or(false)
    {
        return JV::Array(vec![]);
    }
    let mut map = Map::new();
    for pair in t.pairs::<LV, LV>() {
        let Ok((k, v)) = pair else { continue };
        let key = match &k {
            LV::String(s) => s.to_string_lossy(),
            LV::Integer(i) => i.to_string(),
            LV::Number(n) => n.to_string(),
            _ => continue,
        };
        if !v.is_null()
            && matches!(
                v,
                LV::Function(_) | LV::UserData(_) | LV::Thread(_) | LV::LightUserData(_)
            )
        {
            continue;
        }
        map.insert(key, walk(&v, w));
    }
    JV::Object(map)
}

pub fn from_json(lua: &Lua, v: &JV) -> Result<LV> {
    decode(lua, v, None)
}

pub fn decode(lua: &Lua, v: &JV, array: Option<&Table>) -> Result<LV> {
    Ok(match v {
        JV::Null if array.is_some() => LV::NULL,
        JV::Null => LV::Nil,
        JV::Bool(b) => LV::Boolean(*b),
        JV::Number(n) => match n.as_i64() {
            Some(i) => LV::Integer(i),
            None => LV::Number(n.as_f64().unwrap_or(0.0)),
        },
        JV::String(s) => LV::String(lua.create_string(s)?),
        JV::Array(a) => {
            let t = lua.create_table_with_capacity(a.len(), 0)?;
            if let Some(mt) = array {
                t.set_metatable(Some(mt.clone()))?;
            }
            for (i, item) in a.iter().enumerate() {
                t.raw_seti(i + 1, decode(lua, item, array)?)?;
            }
            LV::Table(t)
        }
        JV::Object(o) => {
            let t = lua.create_table_with_capacity(0, o.len())?;
            for (k, item) in o {
                t.raw_set(k.as_str(), decode(lua, item, array)?)?;
            }
            LV::Table(t)
        }
    })
}

pub fn str_field(t: &Table, key: &str) -> String {
    match t.raw_get::<LV>(key) {
        Ok(LV::String(s)) => s.to_string_lossy(),
        Ok(LV::Integer(i)) => i.to_string(),
        Ok(LV::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

pub fn num_field(t: &Table, key: &str) -> Option<f64> {
    match t.raw_get::<LV>(key) {
        Ok(LV::Integer(i)) => Some(i as f64),
        Ok(LV::Number(n)) if n.is_finite() => Some(n),
        _ => None,
    }
}

pub fn bool_field(t: &Table, key: &str) -> Option<bool> {
    match t.raw_get::<LV>(key) {
        Ok(LV::Boolean(b)) => Some(b),
        _ => None,
    }
}

pub fn json_str(out: &mut String, s: &str) {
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
