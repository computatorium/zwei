use std::{fs, path::PathBuf, process::Command};
use zwei_core::Core;

struct Scratch(PathBuf);
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn boot() -> (Scratch, std::rc::Rc<Core>) {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    let root = Scratch(PathBuf::from(
        std::str::from_utf8(&temp.stdout).unwrap().trim(),
    ));
    fs::create_dir_all(root.0.join("config")).unwrap();
    std::env::set_var("ZWEI_CONFIG_DIR", root.0.join("config"));
    std::env::set_var("ZWEI_DATA_DIR", root.0.join("data"));
    std::env::set_var("HOME", &root.0);
    let core = Core::new(None);
    core.boot();
    (root, core)
}

/// Each check returns nil when it passes, else what went wrong.
const CHECKS: &str = r#"
  local task, fails = zwei._task, {}
  local function eq(name, got, want)
    if got ~= want then fails[#fails + 1] = name .. ": got " .. tostring(got) .. ", want " .. tostring(want) end
  end

  eq("plain bug", select(2, task.plain("x.lua:3: boom")), true)
  eq("plain msg", task.plain('[string "a"]:1: b.lua:2: boom\nstack traceback:\n...'), "boom")
  eq("plain fail", select(2, task.plain("Not found")), false)
  local ok, err = pcall(zwei.fail, "Nope")
  eq("fail", err, "Nope")

  local calls, resume = 0, nil
  local function slow()
    calls = calls + 1
    return task.suspend(function(done) resume = done end)
  end
  local a, b
  zwei.go(function() a = zwei.store.cache("k", 60, slow, { mem = true }) end)
  zwei.go(function() b = zwei.store.cache("k", 60, slow, { mem = true }) end)
  resume(42)
  eq("single flight", calls, 1)
  eq("first", a, 42)
  eq("second", b, 42)
  eq("hit", zwei.store.cache("k", 60, slow, { mem = true }), 42)
  local v, e = zwei.store.cache("bad", 60, function() error("down", 0) end, { mem = true })
  eq("error", e, "down")

  eq("split plain", #zwei.str.split("a.b.c", "."), 3)
  eq("split ws", #zwei.str.split(" a  b "), 4)
  eq("keys", table.concat(zwei.tbl.keys { [10] = 1, [9] = 1, x = 1 }, ","), "9,10,x")
  eq("plural", zwei.str.plural(2, "match"), "2 matches")
  eq("join", zwei.str.join(" · ", "a", nil, "", "b"), "a · b")
  eq("bytes", zwei.str.bytes(1500), "1.5 KB")
  eq("compact", zwei.str.compact(1200), "1.2k")
  eq("upper", zwei.str.case("élan", "upper"), "ÉLAN")
  eq("mdlink", zwei.str.mdlink("a]b", "https://x/(y)"), "[a\\]b](https://x/%28y%29)")
  eq("file url", zwei.url.file("/a b/c#d"), "file:///a%20b/c%23d")

  eq("parse", zwei.time.parse("1h 30m"), 5400)
  eq("parse clock", zwei.time.parse("1:02:03"), 3723)
  eq("parse junk", zwei.time.parse("5m junk"), nil)
  eq("parse max", select(2, zwei.time.parse("2h", { max = 60 })) ~= nil, true)
  eq("fmt hm", zwei.time.fmt(3900, "hm"), "1:05")
  eq("fmt sign", zwei.time.fmt(-90, "clock", { sign = true }), "+1:30")
  local d = os.date("*t", zwei.time.date("dec 25 9am"))
  eq("month day hour", d.hour, 9)
  eq("month day year", d.year, os.date("*t").year)
  eq("tomorrow hour", os.date("*t", zwei.time.date("tomorrow", 14)).hour, 14)

  eq("split tar", select(2, zwei.path.split("a.tar.gz")), "tar.gz")
  local dir = zwei.fs.tmp("zwei-lib-" .. os.time())
  zwei.fs.mkdir(dir)
  zwei.fs.write(dir .. "/x.txt", "1")
  eq("free", zwei.fs.free(dir .. "/x.txt"), dir .. "/x 2.txt")
  eq("free ext", zwei.fs.free(dir .. "/x.txt", "pdf"), dir .. "/x.pdf")
  eq("read max", zwei.fs.read(dir .. "/x.txt", { max = 0 }), "")
  zwei.fs.rm(dir)

  eq("auto clean", zwei.auto.clean("12:30: execution error: Not authorised (-1743)"):find("Automation") ~= nil, true)
  eq("rows", zwei.auto.rows("a\31b\30c\31d", { "x", "y" })[2].y, "d")
  eq("zone", zwei.time.zone.find("tokyo")[1], "Asia/Tokyo")
  local row = task.error_row("Zwei isn't allowed: allow it in Privacy & Security › Automation")
  eq("error row fix", type(row.fix), "function")
  return #fails == 0 and "ok" or table.concat(fails, "\n")
"#;

#[test]
fn library_helpers() {
    let (_root, core) = boot();
    let out: String = core.lua().load(CHECKS).eval().unwrap();
    assert_eq!(out, "ok");
}
