//! Preview a typed Lua expression without sharing the launcher's interpreter or hooks.
use mlua::{HookTriggers, Lua, LuaOptions, Result, StdLib, Table, Value};

pub fn preview(text: &str) -> Result<serde_json::Value> {
    let libs = StdLib::MATH | StdLib::TABLE | StdLib::STRING | StdLib::UTF8 | StdLib::OS;
    let lua = Lua::new_with(libs, LuaOptions::default())?;
    lua.set_memory_limit(512 * 1024)?;
    let env: Table = lua
        .load(
            r#"
            local s = {}
            for _, k in ipairs{"format", "sub", "upper", "lower", "len", "byte", "char", "reverse"} do
              s[k] = string[k]
            end
            getmetatable("").__index = s
            return {math=math, table=table, utf8=utf8, string=s, tostring=tostring,
                    tonumber=tonumber, type=type, pairs=pairs, ipairs=ipairs, select=select,
                    os={date=os.date, time=os.time, clock=os.clock}}
            "#,
        )
        .eval()?;
    lua.set_hook(HookTriggers::new().every_nth_instruction(20_000), |_, _| {
        Err(mlua::Error::runtime("preview limit"))
    })?;
    let value: Value = lua
        .load(format!("return {text}"))
        .set_environment(env)
        .call(())?;
    crate::conv::preview(&value)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn previews_are_bounded_and_independent() {
        assert_eq!(preview("math.min(5, 2)").unwrap(), 2);
        assert!(preview("math.min = nil").is_err());
        assert!(preview("(function() math.min=nil; return 4 end)()").is_ok());
        assert_eq!(preview("math.min(5, 2)").unwrap(), 2);
        assert!(preview("(function() while true do end end)()").is_err());
        assert!(preview("('a'):rep(1000000)").is_err());
        assert!(preview("io.open").is_err());
        assert!(preview("os.execute").unwrap().is_null());
    }
}
