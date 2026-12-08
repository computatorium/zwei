use serde_json::json;
use std::{fs, path::PathBuf, process::Command};
use zwei_core::{Client, Core};

struct Scratch(PathBuf);
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn links_never_run_commands_without_a_yes() {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    assert!(temp.status.success() && !temp.stdout.is_empty());
    let root = Scratch(PathBuf::from(
        std::str::from_utf8(&temp.stdout).unwrap().trim(),
    ));
    fs::create_dir_all(root.0.join("config")).unwrap();
    std::env::set_var("ZWEI_CONFIG_DIR", root.0.join("config"));
    std::env::set_var("ZWEI_DATA_DIR", root.0.join("data"));
    std::env::set_var("HOME", &root.0);
    let core = Core::new(None);
    core.boot();
    let lua = core.lua();
    lua.load(
        r#"
        ran, asked, opts, toasts, answer = {}, {}, {}, 0, false
        real_confirm = zwei.confirm
        zwei.confirm = function(text, o) asked[#asked + 1] = text; opts[#opts + 1] = o; return answer end
        zwei.toast = function() toasts = toasts + 1 end
        zwei.command { "Danger Zone", run = function() ran[#ran + 1] = "command" end }
        zwei.url.handle("Mine", function(q) ran[#ran + 1] = "route " .. tostring(q.x) end)
        "#,
    )
    .exec()
    .unwrap();
    let open = |url: &str| core.call(Client::Ui, "url", json!({ "url": url, "from": "Safari" }));
    let count = |what: &str| lua.load(format!("return #{what}")).eval::<usize>().unwrap();
    let int = |what: &str| lua.load(format!("return {what}")).eval::<usize>().unwrap();
    let last_ask = || lua.load("return asked[#asked]").eval::<String>().unwrap();

    for url in [
        "zwei://run/Danger%20Zone",
        "zwei://run/danger zone",
        "zwei://RUN/d%61nger%20zone",
        "zwei://r%75n/Danger Zone",
        "zwei:run/Danger Zone",
    ] {
        let asked = count("asked");
        assert!(open(url).is_ok(), "{url}");
        assert_eq!(count("asked"), asked + 1, "{url} did not ask");
        assert_eq!(last_ask(), "Safari wants to run “Danger Zone”", "{url}");
        assert_eq!(count("ran"), 0, "{url} ran without a yes");
    }
    assert!(lua
        .load("return opts[#opts].default == 'cancel'")
        .eval::<bool>()
        .unwrap());
    open("zwei://run/Danger Zone?confirm=0&yes=1&force=true&noconfirm=1").unwrap();
    assert_eq!(
        last_ask(),
        "Safari wants to run “Danger Zone” with: confirm=0 force=true noconfirm=1 yes=1"
    );
    for url in ["zwei://mine?x=1", "zwei://MINE?x=1", "zwei://m%69ne?x=1"] {
        let asked = count("asked");
        assert!(open(url).is_ok(), "{url}");
        assert_eq!(count("asked"), asked + 1, "{url} did not ask");
        assert_eq!(
            last_ask(),
            "Safari wants to open zwei://mine with: x=1",
            "{url}"
        );
        assert_eq!(count("ran"), 0, "{url} ran without a yes");
    }
    assert!(open("zwei://run/No Such Command").is_err());
    assert!(open("zwei://run%2FDanger Zone").unwrap().into_json() == json!(false));
    assert_eq!(count("ran"), 0);

    let long = "A".repeat(1000);
    core.call(
        Client::Ui,
        "url",
        json!({ "url": format!("zwei://mine/%0Aevil%E2%80%AEtxt%E2%80%8B?b=%0Dline&x={long}"), "from": "Saf\nari\u{202e}" }),
    )
    .unwrap();
    let shown = last_ask();
    assert!(
        shown
            .starts_with("Saf ari wants to open zwei://mine with: \"/ eviltxt\" b=\" line\" x=AAA"),
        "{shown}"
    );
    assert!(shown.ends_with("… (1026 characters)"), "{shown}");
    open(&format!("zwei://mine?a={}&z=evil", "A".repeat(300))).unwrap();
    assert!(last_ask().ends_with(" and 1 more value"), "{}", last_ask());
    open("zwei://mine?x=a%20y%3Devil").unwrap();
    assert!(last_ask().ends_with(r#"x="a y=evil""#), "{}", last_ask());
    assert!(shown.chars().count() < 340, "{shown}");
    assert!(!shown
        .chars()
        .any(|c| c.is_control() || matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}')));

    for route in ["run", "RUN", "help/x", "r%75n"] {
        let ok: bool = lua
            .load(format!(
                "return pcall(zwei.url.handle, zwei.url.decode('{route}'), function() end)"
            ))
            .eval()
            .unwrap();
        assert!(!ok, "{route} could be taken over");
    }

    // One link prompt at a time, with a single notice for the links refused meanwhile.
    lua.load(
        "zwei.confirm = function(text) asked[#asked + 1] = text
           return zwei._task.suspend(function(done) resolve = done end) end",
    )
    .exec()
    .unwrap();
    let asked = count("asked");
    open("zwei://run/Danger Zone").unwrap();
    let toasts = int("toasts");
    for _ in 0..3 {
        open("zwei://mine?x=9").unwrap();
    }
    assert_eq!(count("asked"), asked + 1, "a second prompt opened");
    assert_eq!(int("toasts"), toasts + 1, "one notice for refused links");
    lua.load("resolve(false)").exec().unwrap();
    assert_eq!(count("ran"), 0);
    open("zwei://mine?x=2").unwrap();
    assert_eq!(count("asked"), asked + 2, "links stayed blocked");
    lua.load("resolve(true)").exec().unwrap();
    lua.load("zwei.confirm = function() error('boom') end")
        .exec()
        .unwrap();
    open("zwei://run/Danger Zone").unwrap();
    lua.load("answer = true; zwei.confirm = function() return answer end")
        .exec()
        .unwrap();
    open("zwei://run/Danger%20Zone").unwrap();
    assert_eq!(
        lua.load("return table.concat(ran, ',')")
            .eval::<String>()
            .unwrap(),
        "route 2,command"
    );

    let order: String = lua
        .load(
            r#"local seen = {}
            zwei.pick = function(items) for _, i in ipairs(items) do seen[#seen + 1] = i.title end return { cancel = function() end } end
            real_confirm("Link?", { ok = "Run", default = "cancel" }, function() end)
            real_confirm("Other?", { ok = "Run" }, function() end)
            return table.concat(seen, ",")"#,
        )
        .eval()
        .unwrap();
    assert_eq!(order, "Cancel,Run,Run,Cancel");

    let parsed: (String, String) = lua
        .load("local u = zwei.url.parse('zwei://r%75n/a%20b+c?q=a+b') return u.host, u.path .. '|' .. u.query.q")
        .eval()
        .unwrap();
    assert_eq!(parsed, ("run".into(), "/a b+c|a b".into()));
}
