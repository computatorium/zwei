use mlua::{Lua, Result, Table, Value as LV};
use serde_json::{Map, Number, Value as JV};
use std::ffi::c_void;

struct Walk {
    path: Vec<*const c_void>,
    nodes: usize,
    bytes: usize,
    strict: bool,
}

pub fn to_json(v: &LV) -> JV {
    Walk::new(false).value(v).unwrap_or(JV::Null)
}

/// A malformed value must never turn a successful save into a partial one.
pub fn checked(v: &LV) -> Result<JV> {
    Walk::new(true).value(v)
}

pub fn persistent(v: &LV) -> Result<JV> {
    Walk {
        // Clipboard history can hold 256 MiB, in addition to pinned entries.
        bytes: 512 << 20,
        ..Walk::new(true)
    }
    .value(v)
}

pub fn preview(v: &LV) -> Result<JV> {
    Walk {
        nodes: 512,
        bytes: 16_384,
        ..Walk::new(true)
    }
    .value(v)
}

impl Walk {
    fn new(strict: bool) -> Self {
        Self {
            path: Vec::new(),
            nodes: 1_000_000,
            bytes: 64 << 20,
            strict,
        }
    }

    fn string(&mut self, s: &mlua::LuaString) -> Result<String> {
        self.bytes = self
            .bytes
            .checked_sub(s.as_bytes().len())
            .ok_or_else(|| mlua::Error::runtime("JSON text exceeds the size limit"))?;
        if self.strict {
            Ok(s.to_str()?.to_owned())
        } else {
            Ok(s.to_string_lossy())
        }
    }

    fn value(&mut self, v: &LV) -> Result<JV> {
        self.nodes = self
            .nodes
            .checked_sub(1)
            .ok_or_else(|| mlua::Error::runtime("Too many JSON values"))?;
        self.item(v)
    }

    fn item(&mut self, v: &LV) -> Result<JV> {
        Ok(match v {
            LV::Boolean(b) => JV::Bool(*b),
            LV::Integer(i) => JV::from(*i),
            LV::Number(n) if n.fract() == 0.0 && n.abs() < 9.0e15 => JV::from(*n as i64),
            LV::Number(n) if n.is_finite() => JV::Number(Number::from_f64(*n).unwrap()),
            LV::String(s) => JV::String(self.string(s)?),
            LV::Table(t) => {
                let ptr = t.to_pointer();
                if self.path.len() >= 64 || self.path.contains(&ptr) {
                    if self.strict {
                        return Err(mlua::Error::runtime("Cyclic or deeply nested JSON table"));
                    }
                    return Ok(JV::Null);
                }
                self.path.push(ptr);
                let out = self.table(t)?;
                self.path.pop();
                out
            }
            LV::Nil => JV::Null,
            v if v.is_null() || !self.strict => JV::Null,
            _ => {
                return Err(mlua::Error::runtime(format!(
                    "Cannot encode {} as JSON",
                    v.type_name()
                )))
            }
        })
    }

    fn table(&mut self, t: &Table) -> Result<JV> {
        let len = t.raw_len();
        if len > self.nodes {
            return Err(mlua::Error::runtime("Too many JSON values"));
        }
        if len > 0
            || t.metatable()
                .is_some_and(|m| m.raw_get::<bool>("__array").unwrap_or(false))
        {
            self.nodes -= len;
            if !self.strict {
                let mut out = Vec::with_capacity(len);
                for i in 1..=len {
                    out.push(self.item(&t.raw_get(i)?)?);
                }
                return Ok(JV::Array(out));
            }
            let mut out = vec![JV::Null; len];
            let mut n = 0;
            for pair in t.pairs::<LV, LV>() {
                let (k, v) = pair?;
                let i = match k {
                    LV::Integer(i) if i > 0 && (i as usize) <= len => i as usize,
                    _ => {
                        return Err(mlua::Error::runtime(
                            "JSON arrays need consecutive integer keys from 1",
                        ))
                    }
                };
                out[i - 1] = self.item(&v)?;
                n += 1;
            }
            if n != len {
                return Err(mlua::Error::runtime(
                    "Fill gaps in JSON arrays with zwei.json.null",
                ));
            }
            return Ok(JV::Array(out));
        }
        let mut map = Map::new();
        for pair in t.pairs::<LV, LV>() {
            let (k, v) = pair?;
            let key = match k {
                LV::String(s) => self.string(&s)?,
                _ if self.strict => {
                    return Err(mlua::Error::runtime("JSON objects need string keys"))
                }
                LV::Integer(i) => i.to_string(),
                LV::Number(n) => n.to_string(),
                _ => continue,
            };
            if !self.strict
                && !v.is_null()
                && matches!(
                    v,
                    LV::Function(_) | LV::UserData(_) | LV::Thread(_) | LV::LightUserData(_)
                )
            {
                continue;
            }
            map.insert(key, self.value(&v)?);
        }
        Ok(JV::Object(map))
    }
}

pub fn plain(lua: &Lua, v: &JV) -> Result<LV> {
    let array = lua.create_table()?;
    array.raw_set("__array", true)?;
    decode(lua, v, Some(&array))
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
