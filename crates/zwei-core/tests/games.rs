use std::{fs, path::PathBuf, process::Command, time::Duration};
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

/// Move generation, rules, the worker search and drawing for the builtin games.
#[test]
fn games() {
    let (_root, core) = boot();
    let lua = core.lua();
    let perft: String = lua
        .load(
            r#"
            local C = require "zwei.builtin.games.chesscore"
            local kiwi = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq -"
            local p, k = C.load(C.START), C.load(kiwi)
            return table.concat({ p:perft(1), p:perft(2), p:perft(3), k:perft(1), k:perft(2) }, " ")
            "#,
        )
        .eval()
        .unwrap();
    assert_eq!(perft, "20 400 8902 48 2039");

    let rules: String = lua
        .load(
            r#"
            local Ch = require "zwei.builtin.games.chess"
            local function cell(n) return (8 - tonumber(n:sub(2))) * 8 + n:byte() - 96 end
            local function mv(s, from, to)
              local m = assert(Ch.legal(Ch, s, cell(from) * 100 + cell(to)), from .. to)
              return Ch.play(s, m), Ch.notation(s, m)
            end
            local out, s, san = {}, Ch.start()
            s, out[#out + 1] = mv(s, "e2", "e4")
            local t = Ch.start()
            for _ = 1, 2 do
              t = mv(t, "g1", "f3") t = mv(t, "g8", "f6") t = mv(t, "f3", "g1") t = mv(t, "f6", "g8")
            end
            out[#out + 1] = Ch.reason(t) .. ":" .. Ch.winner(t)
            local f = Ch.start()
            f = mv(f, "f2", "f3") f = mv(f, "e7", "e5") f = mv(f, "g2", "g4")
            f, san = mv(f, "d8", "h4")
            out[#out + 1] = san .. ":" .. Ch.reason(f) .. ":" .. Ch.winner(f)
            for _, fen in ipairs { "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1", "8/8/8/4k3/8/8/8/4KB2 w - - 0 1",
                                   "8/8/8/4k3/8/8/8/R3K3 w - - 100 80" } do
              out[#out + 1] = Ch.reason(Ch.from(fen))
            end
            local p = Ch.from "8/P6k/8/8/8/8/8/K7 w - - 0 1"
            local c = Ch.pick(p, cell "a8", cell "a7").choose
            out[#out + 1] = #c .. ":" .. Ch.notation(p, c[1]) .. ":" .. Ch.notation(p, c[4])
            return table.concat(out, " | ")
            "#,
        )
        .eval()
        .unwrap();
    assert_eq!(
        rules,
        "e4 | Threefold repetition:0 | Qh4#:Checkmate:-1 | Stalemate | Insufficient material | Fifty-move rule | 4:a8=Q:a8=N"
    );

    lua.load(
        r#"
        searched = {}
        for _, id in ipairs { "tictactoe", "connect4", "chess" } do
          local G = require("zwei.builtin.games." .. id)
          zwei.go(function()
            local s = G.start()
            local m, err = zwei.game.search { rules = G.module, work = G.work, state = s, depth = G.levels.hard.depth,
                                              budget = 0.3 }
            searched[#searched + 1] = (G.legal(G, s, m) and "ok " or "bad ") .. id .. " " .. tostring(err)
          end)
        end
        "#,
    )
    .exec()
    .unwrap();
    for _ in 0..200 {
        core.pump_for(Duration::from_millis(50));
        if lua.load("#searched").eval::<i64>().unwrap() == 3 {
            break;
        }
    }
    let found: String = lua.load("table.concat(searched, ', ')").eval().unwrap();
    assert_eq!(found.matches("ok ").count(), 3, "{found}");

    lua.load(
        r#"
        local orig = zwei._draw
        zwei._draw = function(...)
          local ok, err = xpcall(orig, debug.traceback, ...)
          if not ok then draw_err = err end
          return false
        end
        apps = {}
        for _, id in ipairs { "tictactoe", "connect4", "chess" } do
          local G = require("zwei.builtin.games." .. id)
          local self = zwei.game.play(G)
          self:cancel()
          self.two, self.human = true, 1
          apps[#apps + 1] = self
        end
        local ttt, c4, ch = apps[1], apps[2], apps[3]
        for _, k in ipairs { "1", "4", "2", "5", "3" } do ttt:keypressed(k) end
        for _, k in ipairs { "1", "2", "1", "2", "1", "2", "1" } do c4:keypressed(k) end
        local Ch = require "zwei.builtin.games.chess"
        ch.s, ch.flip = Ch.from "8/P6k/8/8/8/8/8/K7 w - - 0 1", true
        ch:try(9)
        ch:try(1)
        "#,
    )
    .exec()
    .unwrap();
    let draw = |label: &str| {
        for id in 1..=3 {
            let app: i64 = lua.load(format!("apps[{id}]._id")).eval().unwrap();
            let size: (f64, f64) = lua
                .load(format!(
                    "local r = zwei._rpc['ui.render'] {{ app = apps[{id}]._id }} return r.w, r.h"
                ))
                .eval()
                .unwrap();
            for (w, h) in [size, (size.0 * 1.4, size.1), (200.0, 900.0)] {
                core.draw(&format!("node:{app}:1"), w, h, 0.016);
            }
        }
        let err: Option<String> = lua.load("draw_err").eval().unwrap();
        assert!(err.is_none(), "{label}: {}", err.unwrap_or_default());
        let painted: bool = lua
            .load("apps[1].hits and apps[2].hits and apps[3].hits and true or false")
            .eval()
            .unwrap();
        assert!(painted, "{label}: games did not paint");
    };
    draw("playing");
    let state: String = lua
        .load(
            r#"
            local ttt, c4, ch = apps[1], apps[2], apps[3]
            local chosen = ch.choose and #ch.choose.moves or 0
            ch:keypressed("n")
            return table.concat({ tostring(ttt.result), tostring(c4.result), chosen, ch.s.b[1] }, " ")
            "#,
        )
        .eval()
        .unwrap();
    assert_eq!(
        state, "1 1 4 2",
        "X and the first disc win, the pawn becomes a knight"
    );
    draw("finished");
    let restarted: String = lua
        .load(
            r#"
            for _, a in ipairs(apps) do a:keypressed("enter") a:cancel() end
            return tostring(apps[1].result) .. " " .. #apps[1].history .. " " .. #apps[3].log
            "#,
        )
        .eval()
        .unwrap();
    assert_eq!(
        restarted, "nil 0 0",
        "Return starts a new game once one ends"
    );
}
