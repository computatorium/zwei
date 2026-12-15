//! Subprocesses started by Lua, with bounded output and cancellable lifetimes.
use super::{from_json, num_field, rt, str_field};
use crate::state::{ChildPid, Proc, State};
use mlua::{Function, Lua, Table, Value as LV};
use serde_json::{json, Value as JV};
use std::collections::VecDeque;
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::mpsc;
use std::thread::{Builder, JoinHandle};
use std::time::{Duration, Instant};

/// Longest line passed on from a child's output.
const MAX_LINE: usize = 1 << 20;
const MAX_OUTPUT: usize = 16 << 20;

fn command(cmd: &LV, opts: Option<&Table>) -> mlua::Result<(Command, Option<Vec<u8>>, f64)> {
    let mut c = match cmd {
        LV::String(s) => {
            let mut c = Command::new("/bin/sh");
            c.arg("-c").arg(s.to_string_lossy());
            c
        }
        LV::Table(t) => {
            let argv: Vec<String> = t
                .sequence_values::<LV>()
                .flatten()
                .map(|v| match v {
                    LV::String(s) => s.to_string_lossy(),
                    other => other.to_string().unwrap_or_default(),
                })
                .collect();
            let Some((prog, rest)) = argv.split_first() else {
                return Err(rt("empty command"));
            };
            let mut c = Command::new(prog);
            c.args(rest);
            c
        }
        _ => return Err(rt("a command is a string or a list of arguments")),
    };
    c.env("PATH", crate::shellpath::get());
    let (mut stdin, mut timeout) = (None, 0.0);
    if let Some(o) = opts {
        let cwd = str_field(o, "cwd");
        if !cwd.is_empty() {
            c.current_dir(crate::paths::expand(&cwd));
        }
        if let Ok(LV::Table(env)) = o.raw_get::<LV>("env") {
            for (k, v) in env.pairs::<String, String>().flatten() {
                c.env(k, v);
            }
        }
        if let Ok(LV::String(s)) = o.raw_get::<LV>("stdin") {
            stdin = Some(s.as_bytes().to_vec());
        }
        timeout = num_field(o, "timeout").unwrap_or(0.0);
    }
    // A timeout must stop everything the command started, so it needs its own group.
    if !terminal() || timeout > 0.0 {
        c.process_group(0);
    }
    Ok((c, stdin, timeout))
}

/// Whether this process has a terminal. There children stay in its foreground group, so their
/// password prompts work and Ctrl-C reaches them; elsewhere each leads a group that stops as one.
fn terminal() -> bool {
    static TTY: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *TTY.get_or_init(|| std::fs::File::open("/dev/tty").is_ok())
}

/// A descendant can inherit the pipe. Stop on idle after the child exits.
fn read_pipe(
    mut pipe: impl Read + AsRawFd,
    pid: &ChildPid,
    mut consume: impl FnMut(&[u8]) -> bool,
) -> io::Result<()> {
    let mut fd = libc::pollfd {
        fd: pipe.as_raw_fd(),
        events: libc::POLLIN,
        revents: 0,
    };
    let mut chunk = [0; 16 << 10];
    let mut remaining = Duration::from_secs(2);
    loop {
        let exited = pid.exited().then(Instant::now);
        // SAFETY: pipe owns fd throughout the poll.
        match unsafe { libc::poll(&mut fd, 1, 200) } {
            -1 => {
                let e = io::Error::last_os_error();
                if e.kind() != io::ErrorKind::Interrupted {
                    return Err(e);
                }
                continue;
            }
            0 if exited.is_some() => break,
            0 => continue,
            _ => {}
        }
        match pipe.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                if let Some(start) = exited {
                    remaining = remaining.saturating_sub(start.elapsed());
                }
                if !consume(&chunk[..n]) || remaining.is_zero() {
                    break;
                }
            }
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

type Drain = JoinHandle<io::Result<(Vec<u8>, bool)>>;

fn output(pipe: Option<Drain>) -> io::Result<(Vec<u8>, bool)> {
    match pipe {
        Some(thread) => thread
            .join()
            .map_err(|_| io::Error::other("Could not read command output"))?,
        None => Ok((Vec::new(), false)),
    }
}

fn drain(
    pipe: impl Read + AsRawFd + Send + 'static,
    pid: ChildPid,
    mut records: Option<usize>,
) -> io::Result<Drain> {
    Builder::new().spawn(move || {
        let mut buf = Vec::new();
        let mut valid = 0;
        let mut overflow = false;
        read_pipe(pipe, &pid, |chunk| {
            let n = chunk.len().min(MAX_OUTPUT - buf.len());
            buf.extend_from_slice(&chunk[..n]);
            if let Some(left) = &mut records {
                for (i, &b) in chunk[..n].iter().enumerate() {
                    if b == 0 {
                        valid = buf.len() - n + i + 1;
                        *left -= 1;
                        if *left == 0 {
                            pid.signal(libc::SIGKILL);
                            return false;
                        }
                    }
                }
            }
            overflow = n < chunk.len();
            if overflow {
                pid.signal(libc::SIGKILL);
            }
            !overflow
        })?;
        if overflow {
            return Err(io::Error::other("Command output exceeded 16 MiB"));
        }
        if records.is_some() {
            buf.truncate(valid);
        }
        Ok((buf, records == Some(0)))
    })
}

fn stream(
    pipe: impl Read + AsRawFd + Send + 'static,
    pid: ChildPid,
    sp: crate::state::Spawner,
    id: u64,
    epoch: u64,
    kind: &'static str,
) -> io::Result<JoinHandle<()>> {
    Builder::new().spawn(move || {
        let mut pending = VecDeque::<mpsc::Receiver<()>>::new();
        let mut batch = Vec::new();
        let mut line = Vec::new();
        let mut post = |lines: Vec<String>| {
            if pending.len() == 8 && pending.pop_front().unwrap().recv().is_err() {
                return false;
            }
            let (tx, rx) = mpsc::channel();
            pending.push_back(rx);
            sp.post(Box::new(move |core| {
                for line in lines {
                    core.finish(id, epoch, vec![JV::from(kind), JV::String(line)], false);
                }
                let _ = tx.send(());
            }));
            true
        };
        let _ = read_pipe(pipe, &pid, |mut chunk| {
            while !chunk.is_empty() {
                let part = &chunk[..chunk.len().min(MAX_LINE - line.len())];
                let n = part
                    .iter()
                    .position(|b| *b == b'\n')
                    .map_or(part.len(), |i| i + 1);
                line.extend_from_slice(&part[..n]);
                chunk = &chunk[n..];
                if line.len() == MAX_LINE || line.ends_with(b"\n") {
                    batch.push(
                        String::from_utf8_lossy(&line)
                            .trim_end_matches(['\n', '\r'])
                            .to_string(),
                    );
                    line.clear();
                    if batch.len() == 32 && !post(std::mem::take(&mut batch)) {
                        return false;
                    }
                }
            }
            batch.is_empty() || post(std::mem::take(&mut batch))
        });
        if !line.is_empty() {
            post(vec![String::from_utf8_lossy(&line)
                .trim_end_matches('\r')
                .to_string()]);
        }
    })
}

// Keep ownership until the waiter starts. A pipe or thread setup error must reap the child.
struct Running {
    child: Child,
    pid: ChildPid,
}

impl Drop for Running {
    fn drop(&mut self) {
        if !self.pid.exited() {
            self.pid.signal(libc::SIGKILL);
            let _ = self.wait();
        }
    }
}

impl Running {
    fn start(cmd: &mut Command) -> io::Result<Self> {
        let child = cmd.spawn()?;
        Ok(Self {
            pid: ChildPid::new(&child),
            child,
        })
    }

    fn wait(&mut self) -> io::Result<ExitStatus> {
        self.pid.wait(&mut self.child)
    }

    fn collect(mut self, stdin: Option<Vec<u8>>, timeout: f64, records: Option<usize>) -> JV {
        self.read(stdin, timeout, records).unwrap_or_else(
            |e| json!({ "ok": false, "code": -1, "stdout": "", "stderr": e.to_string() }),
        )
    }

    fn read(
        &mut self,
        stdin: Option<Vec<u8>>,
        timeout: f64,
        records: Option<usize>,
    ) -> io::Result<JV> {
        if let (Some(data), Some(mut pipe)) = (stdin, self.child.stdin.take()) {
            Builder::new().spawn(move || {
                let _ = pipe.write_all(&data);
            })?;
        }
        let (done, rx) = mpsc::channel::<()>();
        let deadline = if timeout > 0.0 {
            let pid = self.pid.clone();
            Some(Builder::new().spawn(move || {
                rx.recv_timeout(crate::state::secs(timeout)) == Err(mpsc::RecvTimeoutError::Timeout)
                    && pid.signal(libc::SIGKILL)
            })?)
        } else {
            None
        };
        let err = self
            .child
            .stderr
            .take()
            .map(|p| drain(p, self.pid.clone(), None))
            .transpose()?;
        let out = self
            .child
            .stdout
            .take()
            .map(|p| drain(p, self.pid.clone(), records))
            .transpose()?;
        let status = self.wait()?;
        drop(done);
        let timed_out = deadline.is_some_and(|t| t.join().unwrap_or(false));
        let (stdout, capped) = output(out)?;
        let (stderr, _) = output(err)?;
        let stderr = if timed_out {
            format!("timed out after {timeout}s")
        } else {
            String::from_utf8_lossy(&stderr).into_owned()
        };
        Ok(json!({
            "ok": !timed_out && (capped || status.success()), "code": status.code().unwrap_or(-1),
            "stdout": String::from_utf8_lossy(&stdout), "stderr": stderr,
        }))
    }
}

fn piped(c: &mut Command, stdin: bool) {
    c.stdin(if stdin { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
}

fn spawn_failed(e: std::io::Error) -> JV {
    json!({ "ok": false, "code": 127, "stdout": "", "stderr": e.to_string() })
}

pub(super) fn run(
    lua: &Lua,
    st: &State,
    cmd: LV,
    opts: Option<Table>,
    cb: Function,
) -> mlua::Result<u64> {
    let (mut c, stdin, timeout) = command(&cmd, opts.as_ref())?;
    piped(&mut c, stdin.is_some());
    let records = opts
        .as_ref()
        .and_then(|o| num_field(o, "max_nul_records"))
        .map(|n| (n as usize).clamp(1, 4096));
    if records.is_some() {
        c.stderr(Stdio::null());
    }
    let id = st.next_id();
    st.callbacks
        .borrow_mut()
        .insert(id, lua.create_registry_value(cb)?);
    let (sp, epoch) = (st.spawner.clone(), st.epoch.get());
    let started = Running::start(&mut c).and_then(|child| {
        let pid = child.pid.clone();
        let sp = sp.clone();
        Builder::new().spawn(move || {
            let result = child.collect(stdin, timeout, records);
            sp.post(Box::new(move |core| {
                core.st.procs.borrow_mut().remove(&id);
                core.finish(id, epoch, vec![result], true);
            }));
        })?;
        Ok(pid)
    });
    match started {
        Ok(pid) => {
            st.procs.borrow_mut().insert(id, Proc { pid, stdin: None });
        }
        Err(e) => {
            let res = spawn_failed(e);
            sp.post(Box::new(move |core| {
                core.finish(id, epoch, vec![res], true)
            }));
        }
    }
    Ok(id)
}

pub(super) fn sync(lua: &Lua, st: &State, cmd: LV, opts: Option<Table>) -> mlua::Result<LV> {
    let (mut c, stdin, timeout) = command(&cmd, opts.as_ref())?;
    piped(&mut c, stdin.is_some());
    let (t0, prog) = (
        Instant::now(),
        c.get_program().to_string_lossy().into_owned(),
    );
    let timeout = if timeout > 0.0 { timeout } else { 10.0 };
    let res = match Running::start(&mut c) {
        Ok(child) => child.collect(stdin, timeout, None),
        Err(e) => spawn_failed(e),
    };
    let took = t0.elapsed();
    if !st.headless() && took > Duration::from_millis(250) {
        st.log(
            "warn",
            &format!(
                "{prog} blocked the app for {} ms; run it with zwei.proc.run",
                took.as_millis()
            ),
        );
    }
    from_json(lua, &res)
}

pub(super) fn spawn(
    lua: &Lua,
    st: &State,
    cmd: LV,
    opts: Option<Table>,
    cb: Function,
) -> mlua::Result<(u64, u32)> {
    let (mut c, _, _) = command(&cmd, opts.as_ref())?;
    let detach = opts
        .as_ref()
        .and_then(|o| o.raw_get::<Option<bool>>("detach").ok().flatten())
        .unwrap_or(false);
    if detach {
        c.process_group(0)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
    } else {
        let output = |key| {
            if opts
                .as_ref()
                .is_some_and(|o| matches!(o.raw_get::<LV>(key), Ok(LV::Function(_))))
            {
                Stdio::piped()
            } else {
                Stdio::null()
            }
        };
        c.stdin(Stdio::piped())
            .stdout(output("on_out"))
            .stderr(output("on_err"));
    }
    let callback = lua.create_registry_value(cb)?;
    let mut process = Running::start(&mut c).map_err(rt)?;
    let (id, raw_pid) = (st.next_id(), process.child.id());
    let pid = process.pid.clone();
    // A child that stops reading must not block the caller.
    let stdin = if let Some(mut pipe) = process.child.stdin.take() {
        let (tx, rx) = mpsc::sync_channel::<Vec<u8>>(16);
        Builder::new()
            .spawn(move || {
                for bytes in rx {
                    if pipe.write_all(&bytes).is_err() {
                        break;
                    }
                }
            })
            .map_err(rt)?;
        Some(tx)
    } else {
        None
    };
    let (sp, epoch) = (st.spawner.clone(), st.epoch.get());
    let out = process
        .child
        .stdout
        .take()
        .map(|r| stream(r, pid.clone(), sp.clone(), id, epoch, "out"))
        .transpose()
        .map_err(rt)?;
    let err = process
        .child
        .stderr
        .take()
        .map(|r| stream(r, pid.clone(), sp.clone(), id, epoch, "err"))
        .transpose()
        .map_err(rt)?;
    Builder::new()
        .spawn(move || {
            let code = process.wait().ok().and_then(|s| s.code()).unwrap_or(-1);
            for reader in [out, err].into_iter().flatten() {
                let _ = reader.join();
            }
            sp.post(Box::new(move |core| {
                core.st.procs.borrow_mut().remove(&id);
                core.finish(id, epoch, vec![json!("exit"), json!(code)], true);
            }));
        })
        .map_err(rt)?;
    if !detach {
        st.procs.borrow_mut().insert(id, Proc { pid, stdin });
    }
    st.callbacks.borrow_mut().insert(id, callback);
    Ok((id, raw_pid))
}

pub(super) fn write(st: &State, id: u64, data: mlua::LuaString) -> bool {
    let mut procs = st.procs.borrow_mut();
    let Some(p) = procs.get_mut(&id) else {
        return false;
    };
    let bytes = data.as_bytes();
    if bytes.is_empty() {
        return p.stdin.take().is_some();
    }
    bytes.len() <= MAX_LINE
        && p.stdin
            .as_ref()
            .is_some_and(|tx| tx.try_send(bytes.to_vec()).is_ok())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn run(script: &str, records: Option<usize>) -> JV {
        let mut c = Command::new("/bin/sh");
        c.args(["-c", script]).process_group(0);
        piped(&mut c, false);
        Running::start(&mut c).unwrap().collect(None, 5.0, records)
    }

    #[test]
    fn bounded_output() {
        for (script, records) in [
            ("exec /usr/bin/yes", Some(1)),
            ("exec /usr/bin/yes >&2", None),
        ] {
            let result = run(script, records);
            assert_eq!(result["ok"], false);
            assert_eq!(result["stderr"], "Command output exceeded 16 MiB");
        }
        let result = run(r"printf 'a\000b\000c'", Some(2));
        assert_eq!(result["ok"], true);
        assert_eq!(result["stdout"], "a\0b\0");
    }
    #[test]
    fn failed_setup_reaps_child() {
        let mut c = Command::new("/bin/cat");
        c.stdin(Stdio::piped()).process_group(0);
        let child = Running::start(&mut c).unwrap();
        let pid = child.pid.clone();
        drop(child);
        assert!(pid.exited());
    }
}
