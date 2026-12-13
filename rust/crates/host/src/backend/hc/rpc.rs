//! herdr-core's wire: JSON-RPC 2.0, one message per line on a unix socket
//! (plain mode), and the framed mode `terminal.attach` needs for raw input.
//! Requests each use their own connection, the way herdr's backend does: the
//! core serves connections side by side, so a slow `terminal.send` (it waits
//! out a person's draft) never holds up a screen read.

use crate::backend::BackendError;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::{Duration, Instant};

/// How long the core may take to answer: `terminal.send` waits up to 60 s for
/// a person to send or clear their draft before it types.
pub const ANSWER_TIMEOUT: Duration = Duration::from_secs(70);

/// The longest line read from the core: a terminal list with a long history of
/// labels is small; this only stops a runaway peer filling the host's memory.
const MAX_LINE: u64 = 64 << 20;

/// Why a call did not get its answer.
#[derive(Debug)]
pub enum CallError {
    /// The core answered with an error: its stable `data.kind` and message.
    Rpc { kind: String, message: String },
    /// The exchange itself failed (nothing listening, hang-up, timeout).
    Backend(BackendError),
}

impl From<CallError> for BackendError {
    fn from(e: CallError) -> Self {
        match e {
            CallError::Backend(b) => b,
            CallError::Rpc { kind, message } => {
                BackendError::Failed(format!("herdr-core: {kind}: {message}"))
            }
        }
    }
}

impl From<BackendError> for CallError {
    fn from(e: BackendError) -> Self {
        CallError::Backend(e)
    }
}

fn failed(e: &std::io::Error) -> BackendError {
    match e.kind() {
        std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut => {
            BackendError::Failed("herdr-core did not answer in time".to_string())
        }
        _ => BackendError::Failed(e.to_string()),
    }
}

/// A connection to the core at `path`, with a deadline for each read and write.
///
/// # Errors
/// [`BackendError::Unavailable`] when nothing listens there.
pub fn connect_within(path: &Path, timeout: Duration) -> Result<UnixStream, BackendError> {
    let stream = UnixStream::connect(path).map_err(|e| {
        BackendError::Unavailable(format!(
            "cannot reach herdr-core at {}: {e}",
            path.display()
        ))
    })?;
    stream
        .set_read_timeout(Some(timeout))
        .and_then(|()| stream.set_write_timeout(Some(timeout)))
        .map_err(|e| failed(&e))?;
    Ok(stream)
}

/// One line without its newline; `None` at end of stream before any byte.
///
/// # Errors
/// [`BackendError`] on a read failure or a timeout.
pub fn read_line<R: BufRead>(reader: &mut R) -> Result<Option<Vec<u8>>, BackendError> {
    let mut line = Vec::new();
    let n = reader
        .by_ref()
        .take(MAX_LINE)
        .read_until(b'\n', &mut line)
        .map_err(|e| failed(&e))?;
    if n == 0 {
        return Ok(None);
    }
    if line.last() == Some(&b'\n') {
        line.pop();
    }
    if line.last() == Some(&b'\r') {
        line.pop();
    }
    Ok(Some(line))
}

/// The request line for `method`.
#[must_use]
pub fn request_line(id: u64, method: &str, params: &Value) -> Vec<u8> {
    let mut line = json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params})
        .to_string()
        .into_bytes();
    line.push(b'\n');
    line
}

/// The error of an answer (`{"code", "message", "data": {"kind"}}`).
fn rpc_error(e: &Value) -> CallError {
    CallError::Rpc {
        kind: e
            .pointer("/data/kind")
            .and_then(Value::as_str)
            .unwrap_or("error")
            .to_string(),
        message: e
            .get("message")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
    }
}

/// The `result` of the answer to `id`, or its error.
fn answer_of(reply: &Value) -> Result<Value, CallError> {
    match reply.get("error") {
        Some(e) => Err(rpc_error(e)),
        None => Ok(reply.get("result").cloned().unwrap_or(Value::Null)),
    }
}

/// One call on its own connection.
///
/// # Errors
/// [`CallError`]: the core's error, or the exchange failing.
pub fn call(path: &Path, method: &str, params: &Value) -> Result<Value, CallError> {
    call_within(path, method, params, ANSWER_TIMEOUT)
}

/// [`call`] that gives up on a core that does not answer within `timeout`.
///
/// # Errors
/// [`CallError`]: the core's error, or the exchange failing.
pub fn call_within(
    path: &Path,
    method: &str,
    params: &Value,
    timeout: Duration,
) -> Result<Value, CallError> {
    let stream = connect_within(path, timeout)?;
    (&stream)
        .write_all(&request_line(1, method, params))
        .map_err(|e| CallError::Backend(failed(&e)))?;
    let mut reader = BufReader::new(&stream);
    loop {
        let line = read_line(&mut reader)?.ok_or_else(|| {
            BackendError::Failed("herdr-core closed the connection without answering".to_string())
        })?;
        let Ok(reply) = serde_json::from_slice::<Value>(&line) else {
            continue;
        };
        if reply.get("id") == Some(&json!(1)) {
            return answer_of(&reply);
        }
    }
}

// ---- framed mode: raw input through terminal.attach ----

const FRAME_DATA: u8 = 0;
const FRAME_CREDIT: u8 = 1;
const FRAME_CLOSE: u8 = 2;
const HEADER: usize = 9;

/// How long a paint may take, and how much of it is kept: the paint of a
/// terminal with 10,000 lines of history is a few MiB.
const PAINT_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_PAINT: usize = 32 << 20;
/// The longest end-of-paint marker.
const MARKER_LEN: usize = 8;

fn frame(channel: u32, kind: u8, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(HEADER + payload.len());
    out.extend_from_slice(&channel.to_le_bytes());
    out.push(kind);
    out.extend_from_slice(
        &u32::try_from(payload.len())
            .unwrap_or(u32::MAX)
            .to_le_bytes(),
    );
    out.extend_from_slice(payload);
    out
}

fn read_frame<R: Read>(r: &mut R) -> Result<Option<(u32, u8, Vec<u8>)>, BackendError> {
    let mut header = [0u8; HEADER];
    match r.read_exact(&mut header) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(e) => return Err(failed(&e)),
    }
    let channel = u32::from_le_bytes([header[0], header[1], header[2], header[3]]);
    let len = u32::from_le_bytes([header[5], header[6], header[7], header[8]]) as usize;
    if len > 16 << 20 {
        return Err(BackendError::Failed(
            "herdr-core sent a frame over 16 MiB".to_string(),
        ));
    }
    let mut payload = vec![0; len];
    r.read_exact(&mut payload).map_err(|e| failed(&e))?;
    Ok(Some((channel, header[4], payload)))
}

/// An attached terminal on a framed connection of its own: the channel the
/// core streams the terminal on, first its paint, then its live output.
pub struct Attached {
    stream: UnixStream,
    reader: BufReader<UnixStream>,
    channel: u32,
}

/// How a viewer attaches.
#[derive(Clone, Copy)]
pub struct Viewer {
    /// The viewer's size in cells: an observer's never changes the terminal's.
    pub cols: u64,
    pub rows: u64,
    /// Watch only: never type or resize.
    pub observe: bool,
    /// Scrollback lines to paint first (main screen only).
    pub history: usize,
    /// Join as a viewer that is back after a dropped line, so it takes no
    /// control of the size.
    pub resumed: bool,
}

/// Attaches to `terminal` on a new framed connection.
///
/// # Errors
/// [`CallError`]: the core refused the attach (a finished terminal, one that
/// is waiting for its new shell), or the exchange failed.
pub fn attach(path: &Path, terminal: &str, viewer: Viewer) -> Result<Attached, CallError> {
    attach_within(path, terminal, viewer, ANSWER_TIMEOUT)
}

/// [`attach`] with a deadline for each read and write.
///
/// # Errors
/// As [`attach`].
pub fn attach_within(
    path: &Path,
    terminal: &str,
    viewer: Viewer,
    timeout: Duration,
) -> Result<Attached, CallError> {
    let stream = connect_within(path, timeout)?;
    let io = |e: std::io::Error| CallError::Backend(failed(&e));
    (&stream)
        .write_all(&request_line(0, "hello", &json!({"framed": true})))
        .map_err(io)?;
    let mut reader = BufReader::new(stream.try_clone().map_err(io)?);
    read_line(&mut reader)?.ok_or_else(|| {
        BackendError::Failed("herdr-core closed the connection without answering".to_string())
    })?;
    let request = json!({"jsonrpc": "2.0", "id": 1, "method": "terminal.attach", "params": {
        "terminal": terminal, "cols": viewer.cols.clamp(1, 65535), "rows": viewer.rows.clamp(1, 65535),
        "observe": viewer.observe, "history": viewer.history, "resumed": viewer.resumed}});
    (&stream)
        .write_all(&frame(0, FRAME_DATA, request.to_string().as_bytes()))
        .map_err(io)?;
    let channel = loop {
        let (ch, kind, payload) = read_frame(&mut reader)?.ok_or_else(|| {
            BackendError::Failed("herdr-core closed the connection without answering".to_string())
        })?;
        if ch != 0 || kind != FRAME_DATA {
            continue;
        }
        let reply: Value = serde_json::from_slice(&payload).unwrap_or(Value::Null);
        let result = answer_of(&reply)?;
        break result["channel"]
            .as_u64()
            .and_then(|c| u32::try_from(c).ok())
            .ok_or_else(|| {
                BackendError::Failed("herdr-core answered the attach without a channel".to_string())
            })?;
    };
    Ok(Attached {
        stream,
        reader,
        channel,
    })
}

impl Attached {
    /// The next frame of the terminal's channel: the kind (data, or close when
    /// the stream ended) and its bytes. Output is acknowledged as it is taken, so
    /// the core never stops sending for want of credit. `None` when the
    /// connection ended.
    ///
    /// # Errors
    /// [`BackendError`] on a read failure or a timeout.
    pub fn next(&mut self) -> Result<Option<(u8, Vec<u8>)>, BackendError> {
        loop {
            let Some((ch, kind, payload)) = read_frame(&mut self.reader)? else {
                return Ok(None);
            };
            if ch != self.channel {
                continue;
            }
            if kind == FRAME_DATA {
                // Best effort: a stream that is being closed no longer takes credit,
                // and the output it carried has been seen either way.
                let credit = u32::try_from(payload.len()).unwrap_or(u32::MAX);
                let _ = (&self.stream).write_all(&frame(
                    self.channel,
                    FRAME_CREDIT,
                    &credit.to_le_bytes(),
                ));
            }
            if kind == FRAME_DATA || kind == FRAME_CLOSE {
                return Ok(Some((kind, payload)));
            }
        }
    }

    /// Input for the terminal, as a keyboard would send it.
    ///
    /// # Errors
    /// [`BackendError`] when the connection is gone.
    pub fn send(&self, bytes: &[u8]) -> Result<(), BackendError> {
        for chunk in bytes.chunks(64 << 10) {
            (&self.stream)
                .write_all(&frame(self.channel, FRAME_DATA, chunk))
                .map_err(|e| failed(&e))?;
        }
        Ok(())
    }

    /// Detaches, and waits for the core's own end of the channel: what was sent
    /// before it has been taken. A stream that ended for another reason (the
    /// program exited) ends the wait too.
    ///
    /// # Errors
    /// [`BackendError`] when the connection is gone.
    pub fn detach(mut self) -> Result<(), BackendError> {
        (&self.stream)
            .write_all(&frame(self.channel, FRAME_CLOSE, &[]))
            .map_err(|e| failed(&e))?;
        while let Some((kind, _)) = self.next()? {
            if kind == FRAME_CLOSE {
                break;
            }
        }
        Ok(())
    }

    /// A handle that ends this attach from another thread: it makes a blocked
    /// [`next`](Self::next) return.
    ///
    /// # Errors
    /// [`BackendError`] when the connection cannot be duplicated.
    pub fn closer(&self) -> Result<UnixStream, BackendError> {
        self.stream.try_clone().map_err(|e| failed(&e))
    }

    /// No read deadline from here on: a quiet terminal says nothing for hours.
    ///
    /// # Errors
    /// [`BackendError`] when the socket refuses the option.
    pub fn wait_forever(&self) -> Result<(), BackendError> {
        self.stream.set_read_timeout(None).map_err(|e| failed(&e))
    }
}

/// Types `bytes` into `terminal` as a keyboard would: an attach that does not
/// resize (it names the terminal's own size, and joins as a returning viewer),
/// the bytes as input, and a detach. `terminal.send` always presses Enter and
/// `terminal.keys` takes key names, so text that is neither goes this way.
///
/// # Errors
/// [`CallError`]: the core refused the attach, or the exchange failed.
pub fn type_bytes(
    path: &Path,
    terminal: &str,
    cols: u64,
    rows: u64,
    bytes: &[u8],
) -> Result<(), CallError> {
    let attached = attach(
        path,
        terminal,
        Viewer {
            cols,
            rows,
            observe: false,
            history: 0,
            resumed: true,
        },
    )?;
    attached.send(bytes)?;
    Ok(attached.detach()?)
}

/// The first paint of `terminal` as the core sends it to a new viewer: the
/// screen and `history` rows above it, colours kept. A watching viewer, so the
/// terminal's size and the person's view are left alone.
///
/// # Errors
/// [`CallError`]: the core refused the attach, did not paint in time, or the
/// exchange failed.
pub fn paint(
    path: &Path,
    terminal: &str,
    cols: u64,
    rows: u64,
    history: usize,
) -> Result<Vec<u8>, CallError> {
    paint_within(
        path,
        terminal,
        cols,
        rows,
        history,
        MAX_PAINT,
        PAINT_TIMEOUT,
    )
}

/// [`paint`] with its limits: the most bytes kept and the longest it may take.
///
/// # Errors
/// As [`paint`].
pub fn paint_within(
    path: &Path,
    terminal: &str,
    cols: u64,
    rows: u64,
    history: usize,
    max_bytes: usize,
    timeout: Duration,
) -> Result<Vec<u8>, CallError> {
    let started = Instant::now();
    let mut attached = attach_within(
        path,
        terminal,
        Viewer {
            cols,
            rows,
            observe: true,
            history,
            resumed: false,
        },
        timeout,
    )?;
    let mut bytes: Vec<u8> = Vec::new();
    while let Some((kind, payload)) = attached.next()? {
        if kind == FRAME_CLOSE {
            break;
        }
        // The marker may begin in what came before: look from a little earlier.
        let from = bytes.len().saturating_sub(MARKER_LEN);
        bytes.extend_from_slice(&payload);
        if let Some(end) = super::vt::paint_end(&bytes[from..]) {
            bytes.truncate(from + end);
            // Dropping the connection detaches; the paint is what was asked for.
            return Ok(bytes);
        }
        // A paint is as big as a screen and its history; a busy terminal that
        // never paints must not fill the host, or hold a request for ever.
        if bytes.len() > max_bytes || started.elapsed() > timeout {
            break;
        }
    }
    Err(BackendError::Failed("herdr-core did not paint the terminal".to_string()).into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_frame_is_channel_kind_length_then_payload() {
        assert_eq!(
            frame(7, FRAME_DATA, b"ab"),
            [7, 0, 0, 0, 0, 2, 0, 0, 0, b'a', b'b']
        );
        let mut bytes: &[u8] = &frame(7, FRAME_CLOSE, &[]);
        assert_eq!(
            read_frame(&mut bytes).ok().flatten(),
            Some((7, FRAME_CLOSE, vec![]))
        );
        assert!(matches!(read_frame(&mut bytes), Ok(None)));
    }

    #[test]
    fn an_error_answer_keeps_the_cores_kind() {
        let reply = json!({"id": 1, "error": {"code": -32000, "message": "no terminal t9",
            "data": {"kind": "not_found"}}});
        assert!(matches!(
            answer_of(&reply),
            Err(CallError::Rpc { kind, message }) if kind == "not_found" && message == "no terminal t9"
        ));
    }

    // ---- fuzz ----

    use crate::backend::testrng::Rng;

    #[test]
    fn fuzz_frames_from_a_bad_core_are_errors_not_panics_or_huge_allocations() {
        for seed in 0..3000u64 {
            let mut rng = Rng::new(seed);
            let n = rng.below(40);
            let mut bytes: Vec<u8> = (0..n).map(|_| (rng.next() & 0xff) as u8).collect();
            if rng.chance(3) && bytes.len() >= 9 {
                // A header that names a plausible length, then maybe too few bytes.
                let len = u32::try_from(rng.below(24)).unwrap_or(0);
                bytes[5..9].copy_from_slice(&len.to_le_bytes());
            }
            let mut r: &[u8] = &bytes;
            while let Ok(Some((_, _, payload))) = read_frame(&mut r) {
                assert!(payload.len() <= 16 << 20);
            }
        }
        // A frame that claims more than the cap is refused before it is allocated.
        let mut bad = vec![0u8, 0, 0, 0, 0];
        bad.extend((17u32 << 20).to_le_bytes());
        let mut r: &[u8] = &bad;
        assert!(read_frame(&mut r).is_err());
    }

    #[test]
    fn fuzz_any_answer_is_a_result_or_an_error_with_a_kind() {
        let weird = [
            Value::Null,
            json!(1),
            json!("s"),
            json!([]),
            json!({"error": null}),
            json!({"error": 5}),
            json!({"error": {"data": 3, "message": 4}}),
            json!({"result": null}),
            json!({"error": {"message": "m", "data": {"kind": "not_found"}}}),
            json!({"id": 1, "result": {"a": 1}}),
        ];
        for v in &weird {
            match answer_of(v) {
                Ok(_) => {}
                Err(CallError::Rpc { kind, .. }) => assert!(!kind.is_empty()),
                Err(CallError::Backend(_)) => panic!("an answer is never a transport failure"),
            }
        }
    }

    #[test]
    fn fuzz_lines_are_split_without_their_newline_and_without_panics() {
        for seed in 0..2000u64 {
            let mut rng = Rng::new(seed);
            let bytes: Vec<u8> = (0..rng.below(60))
                .map(|_| *rng.pick(&[b'a', b'\n', b'\r', b'{', 0xff, 0]))
                .collect();
            let mut r = std::io::BufReader::new(&bytes[..]);
            let mut lines = 0;
            while let Ok(Some(line)) = read_line(&mut r) {
                assert!(!line.contains(&b'\n'), "seed {seed}");
                lines += 1;
                assert!(lines <= bytes.len() + 1);
            }
        }
    }

    /// A core that answers an attach and then sends `frames` as the terminal's channel (1).
    fn painting_core(
        frames: Vec<Vec<u8>>,
        then_forever: bool,
    ) -> (tempfile::TempDir, std::path::PathBuf) {
        let dir = tempfile::tempdir().expect("dir");
        let path = dir.path().join("c.sock");
        let listener = std::os::unix::net::UnixListener::bind(&path).expect("bind");
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let frames = frames.clone();
                std::thread::spawn(move || {
                    let mut reader = BufReader::new(&stream);
                    let mut hello = String::new();
                    let _ = reader.read_line(&mut hello);
                    let _ = (&stream).write_all(b"{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{}}\n");
                    let Ok(Some((0, 0, _request))) = read_frame(&mut reader) else {
                        return;
                    };
                    let reply = json!({"jsonrpc": "2.0", "id": 1, "result": {"channel": 1}});
                    let _ =
                        (&stream).write_all(&frame(0, FRAME_DATA, reply.to_string().as_bytes()));
                    for f in &frames {
                        let _ = (&stream).write_all(&frame(1, FRAME_DATA, f));
                    }
                    if then_forever {
                        loop {
                            if (&stream)
                                .write_all(&frame(1, FRAME_DATA, &[b'x'; 1024]))
                                .is_err()
                            {
                                return;
                            }
                            std::thread::sleep(Duration::from_millis(1));
                        }
                    }
                });
            }
        });
        (dir, path)
    }

    #[test]
    fn a_paint_is_whole_even_when_its_end_marker_is_cut_between_frames() {
        let (_dir, path) =
            painting_core(vec![b"rows\x1b[?90".to_vec(), b"01lMORE".to_vec()], false);
        let paint = paint(&path, "t1", 80, 24, 0).expect("paint");
        assert_eq!(paint, b"rows");
    }

    #[test]
    fn a_core_that_never_ends_the_paint_is_not_waited_on_or_stored_without_limit() {
        let (_dir, path) = painting_core(vec![], true);
        let started = Instant::now();
        let err = paint_within(&path, "t1", 80, 24, 0, 8 << 10, Duration::from_secs(5));
        assert!(err.is_err());
        assert!(
            started.elapsed() < Duration::from_secs(4),
            "stopped by the size, not the clock"
        );
        let started = Instant::now();
        let err = paint_within(
            &path,
            "t1",
            80,
            24,
            0,
            usize::MAX,
            Duration::from_millis(300),
        );
        assert!(err.is_err());
        assert!(
            started.elapsed() < Duration::from_secs(3),
            "stopped by the clock"
        );
    }
}
