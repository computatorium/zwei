use serde_json::{json, Value};
use std::{fs, path::PathBuf, process::Command};
use zwei_core::{Client, Core};

struct Scratch(PathBuf);
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn launcher_routes_workflow_input() {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    assert!(temp.status.success());
    let root = Scratch(PathBuf::from(
        std::str::from_utf8(&temp.stdout).unwrap().trim(),
    ));
    let config = root.0.join("config");
    let flows = config.join("flows");
    fs::create_dir_all(&flows).unwrap();
    std::env::set_var("ZWEI_CONFIG_DIR", &config);
    std::env::set_var("ZWEI_DATA_DIR", root.0.join("data"));
    std::env::set_var("HOME", &root.0);
    for (file, title, alias) in [
        ("long", "My Cool Workflow", "héllo"),
        ("short", "My Cool", "mc"),
    ] {
        fs::write(
            flows.join(format!("{file}.lua")),
            format!(
                r#"
local f = require("zwei.flow").new {{ name = "{title}" }}
local c = f:command {{ "{title}", alias = "{alias}" }}
f:wire(c, f:toast {{ "{file}: {{input}}" }})
return f
"#
            ),
        )
        .unwrap();
    }
    let core = Core::new(None);
    core.boot();
    let lua = core.lua();
    lua.load("calls = {}; zwei.toast = function(s) calls[#calls + 1] = s end")
        .exec()
        .unwrap();
    let rpc = |client, method, args| core.call(client, method, args).unwrap().into_json();
    let query = |client, text: &str| rpc(client, "query", json!({"text":text}));
    let activate = |client, q: &Value, name: &str, key| {
        let index = q["items"]
            .as_array()
            .unwrap()
            .iter()
            .position(|i| i["title"] == name)
            .unwrap_or_else(|| panic!("missing {name} in {q}"));
        rpc(
            client,
            "activate",
            json!({"gen":q["gen"],"index":index,"key":key}),
        )
    };
    let last = || lua.load("return calls[#calls]").eval::<String>().unwrap();
    let raw = "Case  matters:  café, 世界! {literal}  ";
    let title = "My Cool Workflow";
    let q = query(Client::Ui, &format!("my COOL workflow {raw}"));
    assert_eq!(q["items"][0]["subtitle"], raw);
    query(Client::Remote, "mc another value");
    activate(Client::Ui, &q, title, "enter");
    assert_eq!(last(), format!("long: {raw}"));
    let q = query(Client::Remote, "HÉLLO other: text?");
    activate(Client::Remote, &q, title, "enter");
    assert_eq!(last(), "long: other: text?");
    let q = query(Client::Ui, title);
    activate(Client::Ui, &q, title, "enter");
    assert_eq!(last(), "long: ");
    let q = query(Client::Ui, "my workflow");
    activate(Client::Ui, &q, title, "drill");
    let text = "  testing two words, again!  ";
    let p = query(Client::Ui, text);
    activate(Client::Ui, &p, text.trim(), "enter");
    assert_eq!(last(), format!("long: {text}"));
    let q = query(Client::Ui, "héllo");
    activate(Client::Ui, &q, title, "drill");
    let before = lua.load("return #calls").eval::<usize>().unwrap();
    rpc(Client::Ui, "view.pop", json!({}));
    assert_eq!(before, lua.load("return #calls").eval::<usize>().unwrap());
    rpc(
        Client::Remote,
        "run",
        json!({"name":"My Cool Workflow","args":"direct input!"}),
    );
    assert_eq!(last(), "long: direct input!");
    rpc(Client::Remote, "run", json!({"name":"mc partial match?"}));
    assert_eq!(last(), "short: partial match?");
    rpc(Client::Remote, "run", json!({"name":title,"args":false}));
    assert_eq!(last(), "long: false");

    lua.load(
        "zwei.option.set('launcher.aliases', {['open note'] = 'My Cool Workflow'}, {save=false})",
    )
    .exec()
    .unwrap();
    let q = query(Client::Ui, "Open\u{2003}Note Résumé? Yes!");
    assert_eq!(q["items"][0]["title"], title);
    let menu = rpc(
        Client::Ui,
        "view.actions",
        json!({"gen":q["gen"],"index":0}),
    );
    query(Client::Ui, "mc replacement text");
    rpc(
        Client::Ui,
        "view.actions.activate",
        json!({"id":menu["id"],"path":[0]}),
    );
    assert_eq!(last(), "long: Résumé? Yes!");
    let recent = query(Client::Ui, "");
    assert!(recent["items"]
        .as_array()
        .unwrap()
        .iter()
        .any(|item| item["title"] == title));
    lua.load("zwei.option.set('launcher.aliases', {}, {save=false})")
        .exec()
        .unwrap();
    assert!(core
        .call(Client::Remote, "run", json!({"name":"open note old alias"}))
        .is_err());

    let twin = flows.join("twin.lua");
    fs::write(
        &twin,
        r#"
local f = require("zwei.flow").new {name="Second workflow"}
local c = f:command {"Different title", alias="héllo"}
f:wire(c, f:toast {"twin: {input}"})
return f
"#,
    )
    .unwrap();
    lua.globals().set("twin", twin.to_str().unwrap()).unwrap();
    lua.load("assert(require('zwei.flow').load(twin))")
        .exec()
        .unwrap();
    let q = query(Client::Ui, "héllo shared");
    assert_eq!(q["items"].as_array().unwrap().len(), 2);
    activate(Client::Ui, &q, "Different title", "enter");
    assert_eq!(last(), "twin: shared");
    assert!(core
        .call(Client::Remote, "run", json!({"name":"héllo ambiguous"}))
        .is_err());
    lua.load("require('zwei.flow').flows[twin]:_stop()")
        .exec()
        .unwrap();

    lua.load("zwei.command {'My Cool Document', run=function() calls[#calls+1]='ordinary' end}")
        .exec()
        .unwrap();
    let q = query(Client::Ui, "My Cool Document");
    activate(Client::Ui, &q, "My Cool Document", "enter");
    assert_eq!(last(), "ordinary");
    let path = flows.join("long.lua");
    let updated = fs::read_to_string(&path)
        .unwrap()
        .replace("name =", "disabled = true, name =");
    fs::write(&path, updated).unwrap();
    lua.globals()
        .set("flow_path", path.to_str().unwrap())
        .unwrap();
    lua.load("assert(require('zwei.flow').load(flow_path))")
        .exec()
        .unwrap();
    assert!(core
        .call(Client::Remote, "run", json!({"name":"héllo disabled"}))
        .is_err());
    let q = query(Client::Ui, "héllo disabled");
    assert!(q["items"]
        .as_array()
        .unwrap()
        .iter()
        .all(|item| item["title"] != title));
}
