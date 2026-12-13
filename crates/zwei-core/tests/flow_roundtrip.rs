use serde_json::{json, Value};
use std::{fs, path::PathBuf, process::Command};
use zwei_core::{flow, Client, Core};

fn same_graph(a: &Value, b: &Value, why: &str) {
    assert_eq!(a["meta"], b["meta"], "{why}: meta");
    assert_eq!(a["nodes"], b["nodes"], "{why}: nodes");
    let mut wa: Vec<String> = a["wires"]
        .as_array()
        .unwrap()
        .iter()
        .map(|w| w.to_string())
        .collect();
    let mut wb: Vec<String> = b["wires"]
        .as_array()
        .unwrap()
        .iter()
        .map(|w| w.to_string())
        .collect();
    wa.sort();
    wb.sort();
    assert_eq!(wa, wb, "{why}: wires");
    let code = |g: &Value| -> Vec<String> {
        let mut c: Vec<String> = g["code"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| c["code"].as_str().unwrap().trim_end().to_string())
            .collect();
        c.sort();
        c
    };
    assert_eq!(code(a), code(b), "{why}: code");
}

/// Every property a file must keep: a no-op edit is byte-identical, the canonical
/// rendering parses back to the same graph, and both renderings are fixed points.
fn holds(src: &str, why: &str) {
    let g = flow::parse(src);
    assert_eq!(
        flow::render_edit(&g, Some(src)).unwrap(),
        src,
        "{why}: no-op edit changed the file"
    );
    assert_eq!(flow::lint(src, "fmt").2, None, "{why}: lint");
    if g["computedMeta"] == true {
        return;
    }
    let canon = flow::render(&g).unwrap();
    let again = flow::parse(&canon);
    same_graph(&g, &again, why);
    assert_eq!(
        flow::render(&again).unwrap(),
        canon,
        "{why}: canonical render is not a fixed point"
    );
    assert_eq!(
        flow::render_edit(&again, Some(&canon)).unwrap(),
        canon,
        "{why}: merge of canonical"
    );
}

fn templates() -> Vec<(String, String)> {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../lua/zwei/flows/templates");
    let mut out: Vec<(String, String)> = fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "lua"))
        .map(|p| (p.display().to_string(), fs::read_to_string(&p).unwrap()))
        .collect();
    out.sort();
    out
}

#[test]
fn templates_round_trip() {
    let all = templates();
    assert!(all.len() >= 20);
    for (name, src) in all {
        holds(&src, &name);
    }
}

const HAND: &[(&str, &str)] = &[
    ("comments and blank lines", r#"-- My workflow
-- does things
local flow = require "zwei.flow"
local f = flow.new { name = "Hand", icon = "hand.raised" } -- meta

-- helper
local function shout(s) return s:upper() end

local go = f:command { "Go" } -- trigger
local up = f:map {
  shout, -- the helper
  -- trailing note
}

-- wiring
f:wire(go, up)

return f
"#),
    ("odd spacing and quotes", "local wf=require('zwei.flow')\nlocal job=wf.new{name='Odd';icon=\"x\"}\nlocal a=job:command{'A',alias=\"aa\"}\nlocal b = job:toast  {  [[\nmulti\nline]]  }\njob:wire(a,b)\nreturn job\n"),
    ("labelled ports", "local flow = require \"zwei.flow\"\nlocal f = flow.new { name = \"Ports\" }\nlocal s = f:switch { cases = { \"light mode\", \"dark\" } }\nlocal a = f:toast { \"a\" }\nlocal b = f:toast { \"b\" }\nf:wire(s[\"light mode\"], a)\nf:wire(s.dark, b)\nf:wire(s.no, a)\nreturn f\n"),
    ("computed meta", "local flow = require \"zwei.flow\"\nlocal opts = { name = \"Computed\" }\nlocal f = flow.new(opts)\nlocal a = f:command { \"Computed\" }\nreturn f\n"),
    ("string call and semicolons", "local flow = require \"zwei.flow\"\nlocal f = flow.new { name = \"S\" }\nlocal a = f:command \"S\";\nlocal b = f:toast { \"x\" };\nf:wire(a, b)\nreturn f\n"),
    ("continued lines and escapes", "local flow = require \"zwei.flow\"\nlocal f = flow.new { name = \"C\" }\nlocal base = \"a\"\n  .. \"b\"\nlocal t = { 1, 2 }\n-- note between\n  -- more\nlocal a = f:shell { \"echo \\z\n      hi\", n = -2, x = -0.5, h = 0x10, bin = \"\\xff\" }\nreturn f\n"),
    ("unknown code kept", "local flow = require \"zwei.flow\"\nlocal f = flow.new { name = \"U\" }\nif os.getenv(\"X\") then\n  print(\"x\")\nend\nlocal a = f:command { \"U\" }\nlocal b = f:custom_kind { mode = get_mode() }\nf:wire(a, b)\nfor i = 1, 2 do f:note { tostring(i) } end\nreturn f\n\n--[[ zwei:layout\na 40 80\nb 300 80\n]]\n-- after layout\n"),
];

#[test]
fn hand_written_files_survive() {
    for (why, src) in HAND {
        holds(src, why);
    }
    let g = flow::parse(HAND[5].1);
    let args = &g["nodes"][0]["args"];
    assert_eq!(args[1]["value"], -2);
    assert_eq!(args[2]["value"], -0.5);
    assert_eq!(args[3]["code"], "0x10");
    assert_eq!(args[4]["code"], "\"\\xff\"");
    assert_eq!(g["nodes"][0]["comment"], "-- note between\n-- more");
    assert!(g["code"][0]["code"].as_str().unwrap().contains(".. \"b\""));
}

type Edit = fn(&mut Value);

fn node<'a>(g: &'a mut Value, id: &str) -> &'a mut Value {
    g["nodes"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|n| n["id"] == id)
        .unwrap()
}

/// Each edit keeps every other byte of the hand-written file.
#[test]
fn visual_edits_patch_in_place() {
    let src = HAND[0].1;
    let cases: &[(&str, Edit, &[&str], &[&str])] = &[
        ("change a value", |g| node(g, "go")["args"][0]["value"] = json!("Go Now"),
            &["local go = f:command { \"Go Now\" } -- trigger", "shout, -- the helper", "-- My workflow\n-- does things\n"], &[]),
        ("change a code arg", |g| node(g, "up")["args"][0]["code"] = json!("string.lower"),
            &["  string.lower, -- the helper\n  -- trailing note\n}"], &["shout,"]),
        ("rename", |g| {
            node(g, "up")["id"] = json!("loud");
            g["wires"][0]["to"] = json!("loud");
        }, &["local loud = f:map {\n  shout, -- the helper", "f:wire(go, loud)", "-- wiring\n"], &["local up"]),
        ("add keyed arg", |g| node(g, "go")["args"].as_array_mut().unwrap().push(json!({"key": "alias", "value": "g"})),
            &["local go = f:command { \"Go\", alias = \"g\" } -- trigger"], &[]),
        ("add node and wire", |g| {
            g["nodes"].as_array_mut().unwrap().push(json!({"id": "say", "kind": "toast", "args": [{"value": "{input}"}], "comment": ""}));
            g["wires"].as_array_mut().unwrap().push(json!({"from": "up", "port": "out", "to": "say"}));
        }, &["  -- trailing note\n}\nlocal say = f:toast { \"{input}\" }\n\n-- wiring\nf:wire(go, up)\nf:wire(up, say)\n"], &[]),
        ("delete node", |g| {
            g["nodes"].as_array_mut().unwrap().retain(|n| n["id"] != "up");
            g["wires"] = json!([]);
        }, &["local go = f:command { \"Go\" } -- trigger\n\nreturn f\n", "-- helper\nlocal function shout"], &["f:wire", "local up", "-- wiring"]),
        ("comment", |g| node(g, "go")["comment"] = json!("-- starts it"),
            &["-- starts it\nlocal go = f:command { \"Go\" } -- trigger"], &[]),
        ("meta", |g| g["meta"]["name"] = json!("Renamed"),
            &["local f = flow.new { name = \"Renamed\", icon = \"hand.raised\" } -- meta"], &[]),
        ("move", |g| node(g, "go")["pos"] = json!([120, 40]),
            &["return f\n\n--[[ zwei:layout\ngo 120 40\n]]\n"], &[]),
    ];
    for (why, edit, has, lacks) in cases {
        let mut g = flow::parse(src);
        edit(&mut g);
        let out = flow::render_edit(&g, Some(src)).unwrap();
        for h in *has {
            assert!(out.contains(h), "{why}: missing {h:?} in\n{out}");
        }
        for l in *lacks {
            assert!(!out.contains(l), "{why}: still has {l:?} in\n{out}");
        }
        assert!(
            out.contains("local function shout(s) return s:upper() end"),
            "{why}: helper lost"
        );
        let back = flow::parse(&out);
        let strip = |mut v: Value| {
            for n in v["nodes"].as_array_mut().unwrap() {
                n.as_object_mut().unwrap().remove("pos");
            }
            v
        };
        same_graph(&strip(g.clone()), &strip(back.clone()), why);
        assert_eq!(
            flow::render_edit(&back, Some(&out)).unwrap(),
            out,
            "{why}: not a fixed point"
        );
    }
}

#[test]
fn chains_split_and_labels_survive() {
    let src = "local flow = require \"zwei.flow\"\nlocal f = flow.new { name = \"W\" }\nlocal a = f:command { \"W\" }\nlocal b = f:switch { cases = { \"light mode\" } }\nlocal c = f:toast { \"c\" }\nlocal d = f:toast { \"d\" }\n\n-- the path\nf:wire(a, b, c, d)\n\nreturn f\n";
    let mut g = flow::parse(src);
    g["wires"]
        .as_array_mut()
        .unwrap()
        .retain(|w| w["to"] != "c");
    g["wires"]
        .as_array_mut()
        .unwrap()
        .push(json!({"from": "b", "port": "light mode", "to": "c"}));
    let out = flow::render_edit(&g, Some(src)).unwrap();
    assert!(
        out.contains("-- the path\nf:wire(a, b)\nf:wire(c, d)\nf:wire(b[\"light mode\"], c)\n"),
        "{out}"
    );
    same_graph(&g, &flow::parse(&out), "split");
}

#[test]
fn computed_settings_are_left_alone() {
    let src = HAND[3].1;
    let mut g = flow::parse(src);
    assert_eq!(g["computedMeta"], true);
    node(&mut g, "a")["args"][0]["value"] = json!("Still editable");
    let out = flow::render_edit(&g, Some(src)).unwrap();
    assert!(out.contains("local f = flow.new(opts)") && out.contains("\"Still editable\""));
    g["meta"]["name"] = json!("Changed");
    assert!(flow::render_edit(&g, Some(src)).is_err());
    assert!(flow::edit_meta(src, "name", &json!("x")).is_err());
}

#[test]
fn canonical_output_is_stable() {
    let mut g = json!({"meta": {"summary": "s", "icon": "i", "name": "N", "disabled": true}, "module": "flow", "var": "f",
                       "nodes": [], "wires": [], "code": []});
    let a = flow::render(&g).unwrap();
    assert!(
        a.contains(
            "local f = flow.new { name = \"N\", icon = \"i\", summary = \"s\", disabled = true }"
        ),
        "{a}"
    );
    g["meta"] = json!({"disabled": true, "name": "N", "summary": "s", "icon": "i"});
    assert_eq!(flow::render(&g).unwrap(), a);
}

/// A scratch root, holding the env lock for as long as the test uses it:
/// tests run in parallel and every core reads its paths from the environment.
struct Scratch {
    dir: PathBuf,
    _env: std::sync::MutexGuard<'static, ()>,
}

fn env_lock() -> std::sync::MutexGuard<'static, ()> {
    static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
    LOCK.lock().unwrap_or_else(|e| e.into_inner())
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

/// One node of every block kind and preset, chained, renders to Lua that compiles and
/// parses back to the same graph.
#[test]
fn every_kind_round_trips() {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    let root = Scratch {
        dir: PathBuf::from(std::str::from_utf8(&temp.stdout).unwrap().trim()),
        _env: env_lock(),
    };
    std::env::set_var("ZWEI_CONFIG_DIR", root.dir.join("config"));
    std::env::set_var("ZWEI_DATA_DIR", root.dir.join("data"));
    std::env::set_var("HOME", &root.dir);
    let core = Core::new(None);
    core.boot();
    let kinds = core
        .call(Client::Remote, "flow.kinds", json!({}))
        .unwrap()
        .into_json();
    let mut nodes = Vec::new();
    let mut wires: Vec<Value> = Vec::new();
    let mut count = 0;
    for k in kinds.as_array().unwrap() {
        let kind = k["kind"].as_str().unwrap();
        let defaults: Vec<Value> = k["fields"].as_array().into_iter().flatten().map(|f| {
            let d = f.get("default").cloned().unwrap_or(json!(""));
            match f["key"].as_str() {
                Some(key) => json!({"key": key, "value": d}),
                None if f["type"] == "code" => json!({"code": d.as_str().filter(|s| !s.is_empty()).unwrap_or("function(input) return input end")}),
                None => json!({"value": d}),
            }
        }).collect();
        let mut variants = vec![Value::Array(defaults)];
        variants.extend(
            k["presets"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|p| p["args"].clone()),
        );
        for args in variants {
            count += 1;
            let id = format!("{kind}{count}");
            if let Some(prev) = nodes.last().and_then(|n: &Value| n["id"].as_str()) {
                if k["trigger"] != true && k["passive"] != true {
                    let port = k["ports"]
                        .as_array()
                        .and_then(|p| p.last())
                        .and_then(|p| p.as_str())
                        .unwrap_or("out");
                    wires.push(json!({"from": prev, "port": if port == "out" { "out" } else { port }, "to": id}));
                }
            }
            nodes.push(json!({"id": id, "kind": kind, "args": args, "comment": ""}));
        }
    }
    assert!(count > 60, "only {count} kinds");
    let g = json!({"meta": {"name": "Every Kind"}, "module": "flow", "var": "f", "nodes": nodes, "wires": wires, "code": []});
    let src = flow::render(&g).unwrap();
    let back = flow::parse(&src);
    for (a, b) in g["nodes"]
        .as_array()
        .unwrap()
        .iter()
        .zip(back["nodes"].as_array().unwrap())
    {
        let norm = |v: &Value| {
            serde_json::from_str::<Value>(
                &v.to_string()
                    .replace("{}", "[]")
                    .replace(".0,", ",")
                    .replace(".0]", "]")
                    .replace(".0}", "}"),
            )
            .unwrap()
        };
        assert_eq!(norm(&a["args"]), norm(&b["args"]), "{}", a["id"]);
    }
    assert_eq!(back["nodes"].as_array().unwrap().len(), count);
    holds(&src, "every kind");
    let lua = core.lua();
    for chunk in g["nodes"].as_array().unwrap().chunks(150) {
        let part = json!({"meta": {"name": "Chunk"}, "module": "flow", "var": "f", "nodes": chunk, "wires": [], "code": []});
        let src = flow::render(&part).unwrap();
        let err: Option<String> = lua
            .load("local _, e = load(...); return e")
            .call(src.clone())
            .unwrap();
        assert!(err.is_none(), "{err:?}\n{src}");
    }
}

const FORM: &str = "local flow = require \"zwei.flow\"\nlocal f = flow.new { name = \"Brief\" }\n\nlocal start = f:command { \"Brief\" }\nlocal form = f:designer_form {}\n\nf:wire(start, form)\n\n";

/// A designed form is stored as Lua in its block, in a stable order, and reads back unchanged.
#[test]
fn designed_form_is_lua() {
    let tree = json!({"id": "root", "kind": "col", "props": {"title": "Brief", "width": 420},
        "children": [{"id": "name", "kind": "field", "props": {"bind": "name", "label": "Name"}, "children": []},
                     {"id": "tags", "kind": "picker", "props": {"choices": ["a", "b"], "value": "a"}, "children": []}]});
    let legacy = format!(
        "{FORM}--[===[ zwei:designer v1\n{}\n]===]\ndo end\n\nreturn f\n",
        serde_json::to_string_pretty(&tree).unwrap()
    );
    let src = flow::set_design(&legacy, &tree).unwrap();
    assert!(
        !src.contains("zwei:designer v1") && !src.contains("do end"),
        "{src}"
    );
    assert!(
        src.contains("local form = f:designer_form {\n  design = {\n"),
        "{src}"
    );
    assert_eq!(flow::design(&src).unwrap(), tree);
    assert_eq!(
        flow::set_design(&src, &tree).unwrap(),
        src,
        "storing the same tree changed the file"
    );
    let mut reordered = tree.clone();
    reordered["props"] = json!({"width": 420, "title": "Brief"});
    assert_eq!(
        flow::set_design(&src, &reordered).unwrap(),
        src,
        "key order leaked into the file"
    );
    holds(&src, "designed form");
    assert!(flow::set_design(FORM.replace("designer_form", "toast").as_str(), &tree).is_err());
}

/// Old files keep working: the JSON comment reads as the same tree, and the next write moves it into the block.
#[test]
fn designed_form_reads_legacy_comment() {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    let root = Scratch {
        dir: PathBuf::from(std::str::from_utf8(&temp.stdout).unwrap().trim()),
        _env: env_lock(),
    };
    std::env::set_var("ZWEI_CONFIG_DIR", root.dir.join("config"));
    std::env::set_var("ZWEI_DATA_DIR", root.dir.join("data"));
    std::env::set_var("HOME", &root.dir);
    let core = Core::new(None);
    core.boot();
    let call = |m: &str, a: Value| core.call(Client::Remote, m, a).unwrap().into_json();
    let tree = json!({"id": "root", "kind": "col", "props": {"title": "Brief"},
        "children": [{"id": "name", "kind": "field", "props": {"bind": "name", "label": "Name"}, "children": []}]});
    let legacy = format!(
        "{FORM}--[===[ zwei:designer v1\n{}\n]===]\ndo end\n\nreturn f\n",
        serde_json::to_string_pretty(&tree).unwrap()
    );
    let old = call("designer.read", json!({"source": legacy}));
    assert_eq!(
        old["tree"]["children"][0]["props"], tree["children"][0]["props"],
        "{old}"
    );
    assert_eq!(
        call(
            "designer.write",
            json!({"source": legacy, "tree": old["tree"]})
        )["source"],
        json!(legacy)
    );
    let mut next = old["tree"].clone();
    next["props"]["title"] = json!("Renamed");
    let src = call("designer.write", json!({"source": legacy, "tree": next}))["source"]
        .as_str()
        .unwrap()
        .to_string();
    assert!(
        !src.contains("zwei:designer v1") && src.contains("title = \"Renamed\""),
        "{src}"
    );
    assert_eq!(call("designer.read", json!({"source": src}))["tree"], next);
    let fresh = call(
        "designer.write",
        json!({"source": "", "tree": tree, "scaffold": true}),
    )["source"]
        .as_str()
        .unwrap()
        .to_string();
    assert_eq!(
        call("designer.read", json!({"source": fresh}))["tree"]["props"]["title"],
        "Brief",
        "{fresh}"
    );
    holds(&fresh, "scaffolded form");
}

/// A byte order mark is kept as is, and formatting refuses to drop comments.
#[test]
fn bom_and_comments_survive() {
    let template = zwei_core::runtime::file("zwei/flows/templates/append-work-log.lua").unwrap();
    let src = format!("\u{feff}{template}");
    assert_eq!(
        flow::render_edit(&flow::parse(&src), Some(&src)).unwrap(),
        src
    );
    let noted = format!("{template}-- a closing note\n");
    assert!(flow::format(&noted).unwrap_err().contains("a closing note"));
}
