//! A small blocking WebSocket (RFC 6455) over any `Read`/`Write` halves.
//!
//! Why it exists: rex's control plane is JSON over a WebSocket on a local unix
//! socket, and the workspace has no WebSocket, HTTP or TLS crate (the helper
//! stays small and `unsafe_code` is denied). This is the one subset needed:
//! the opening handshake with one subprotocol, text and binary messages,
//! fragmentation, ping/pong and close. No extensions (`permessage-deflate` is
//! never offered), no TLS, no HTTP beyond the upgrade.
//!
//! The reader and the writer are separate halves (`Ws<R, W>`), so a caller can
//! keep one thread blocked in [`Ws::read_message`] while others write through a
//! shared `W`. Every frame goes out in **one** `write_all` of a buffer built by
//! [`text_frame`], so a `W` that serialises `write_all` calls (a mutex) never
//! interleaves two frames; the pong that `read_message` sends goes the same way.
//!
//! Masking: a client masks its frames, a server does not. The mask is framing,
//! not a secret, on a local socket; its bytes come from the std hasher's random
//! keys, which is unpredictable enough for that and needs no `rand` crate.

use std::collections::hash_map::RandomState;
use std::hash::BuildHasher;
use std::io::{self, BufReader, Read, Write};
use std::sync::{Arc, Mutex, PoisonError};

use sha1::{Digest, Sha1};

/// The largest message either side accepts: rex's `limits.max_message_bytes`.
pub const MAX_MESSAGE: usize = 1 << 20;
/// The largest HTTP head read during the handshake.
const MAX_HEAD: usize = 16 * 1024;
const GUID: &str = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

const OP_CONT: u8 = 0x0;
const OP_TEXT: u8 = 0x1;
const OP_BINARY: u8 = 0x2;
const OP_CLOSE: u8 = 0x8;
const OP_PING: u8 = 0x9;
const OP_PONG: u8 = 0xA;

/// Which end of the connection this is: it decides who masks.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    Client,
    Server,
}

/// One complete message (continuation frames already joined).
#[derive(Debug, PartialEq, Eq)]
pub enum Message {
    Text(String),
    Binary(Vec<u8>),
    /// The peer closed; the close has been answered.
    Close,
}

fn invalid(msg: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, msg.to_owned())
}

fn random_u64() -> u64 {
    // A fresh `RandomState` is seeded randomly per instance.
    RandomState::new().hash_one(0u8)
}

fn base64(bytes: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for c in bytes.chunks(3) {
        let n = (u32::from(c[0]) << 16)
            | (u32::from(*c.get(1).unwrap_or(&0)) << 8)
            | u32::from(*c.get(2).unwrap_or(&0));
        out.push(char::from(T[(n >> 18) as usize & 63]));
        out.push(char::from(T[(n >> 12) as usize & 63]));
        out.push(if c.len() > 1 {
            char::from(T[(n >> 6) as usize & 63])
        } else {
            '='
        });
        out.push(if c.len() > 2 {
            char::from(T[n as usize & 63])
        } else {
            '='
        });
    }
    out
}

/// `Sec-WebSocket-Accept` for a `Sec-WebSocket-Key` (RFC 6455 section 4.2.2).
pub fn accept_key(key: &str) -> String {
    let mut h = Sha1::new();
    h.update(key.as_bytes());
    h.update(GUID.as_bytes());
    base64(&h.finalize())
}

/// One frame, ready for a single `write_all`. A client's frame is masked.
fn frame(opcode: u8, payload: &[u8], role: Role) -> Vec<u8> {
    let mask_bit = if role == Role::Client { 0x80 } else { 0 };
    let mut out = Vec::with_capacity(payload.len() + 14);
    out.push(0x80 | opcode);
    match payload.len() {
        n if n < 126 => out.push(mask_bit | n as u8),
        n if n <= usize::from(u16::MAX) => {
            out.push(mask_bit | 126);
            out.extend_from_slice(&(n as u16).to_be_bytes());
        }
        n => {
            out.push(mask_bit | 127);
            out.extend_from_slice(&(n as u64).to_be_bytes());
        }
    }
    if role == Role::Client {
        let key = (random_u64() as u32).to_be_bytes();
        out.extend_from_slice(&key);
        out.extend(payload.iter().enumerate().map(|(i, b)| b ^ key[i % 4]));
    } else {
        out.extend_from_slice(payload);
    }
    out
}

/// A text message as one frame. Writing it is the caller's `write_all`.
pub fn text_frame(text: &str, role: Role) -> Vec<u8> {
    frame(OP_TEXT, text.as_bytes(), role)
}

/// Reads an HTTP head up to the blank line, one byte at a time so nothing
/// after it (the first frame) is consumed.
fn read_head<R: Read>(r: &mut R) -> io::Result<String> {
    let mut head = Vec::new();
    let mut b = [0u8; 1];
    while !head.ends_with(b"\r\n\r\n") {
        if head.len() >= MAX_HEAD {
            return Err(invalid("HTTP head over 16 KiB"));
        }
        if r.read(&mut b)? == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        head.push(b[0]);
    }
    String::from_utf8(head).map_err(|_| invalid("HTTP head is not UTF-8"))
}

/// `(lower-case name, value)` of every header line after the first line.
fn headers(head: &str) -> impl Iterator<Item = (String, &str)> {
    head.split("\r\n").skip(1).filter_map(|l| {
        let (k, v) = l.split_once(':')?;
        Some((k.trim().to_ascii_lowercase(), v.trim()))
    })
}

/// A header value must not smuggle a line break or a space-separated second token.
fn token(s: &str, what: &str) -> io::Result<()> {
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_graphic()) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("{what} must be visible ASCII without spaces"),
        ));
    }
    Ok(())
}

struct Frame {
    fin: bool,
    opcode: u8,
    payload: Vec<u8>,
}

pub struct Ws<R, W> {
    reader: BufReader<R>,
    writer: W,
    role: Role,
}

impl<R: Read, W: Write> Ws<R, W> {
    /// Client handshake: `GET path` with one subprotocol, no extensions.
    pub fn connect(mut reader: R, mut writer: W, path: &str, protocol: &str) -> io::Result<Self> {
        token(path, "path")?;
        token(protocol, "protocol")?;
        let mut nonce = [0u8; 16];
        nonce[..8].copy_from_slice(&random_u64().to_be_bytes());
        nonce[8..].copy_from_slice(&random_u64().to_be_bytes());
        let key = base64(&nonce);
        let request = format!(
            "GET {path} HTTP/1.1\r\nHost: rex\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\
             Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\
             Sec-WebSocket-Protocol: {protocol}\r\n\r\n"
        );
        writer.write_all(request.as_bytes())?;
        writer.flush()?;
        let head = read_head(&mut reader)?;
        let status = head.lines().next().unwrap_or("");
        if status.split_whitespace().nth(1) != Some("101") {
            return Err(invalid(&format!("upgrade refused: {status}")));
        }
        let mut accepted = false;
        let mut echoed = false;
        for (name, value) in headers(&head) {
            match name.as_str() {
                "sec-websocket-accept" => accepted = value == accept_key(&key),
                "sec-websocket-protocol" => echoed = value == protocol,
                _ => {}
            }
        }
        if !accepted {
            return Err(invalid("bad Sec-WebSocket-Accept"));
        }
        if !echoed {
            return Err(invalid("the server did not select the subprotocol"));
        }
        Ok(Self {
            reader: BufReader::new(reader),
            writer,
            role: Role::Client,
        })
    }

    /// Server handshake (for test doubles): takes the upgrade request, answers
    /// 101 when it offers `protocol`.
    pub fn accept(mut reader: R, mut writer: W, protocol: &str) -> io::Result<Self> {
        let head = read_head(&mut reader)?;
        let mut key = None;
        let mut offered = false;
        for (name, value) in headers(&head) {
            match name.as_str() {
                "sec-websocket-key" => key = Some(value.to_owned()),
                "sec-websocket-protocol" => {
                    offered = value.split(',').any(|p| p.trim() == protocol);
                }
                _ => {}
            }
        }
        let key = key.ok_or_else(|| invalid("no Sec-WebSocket-Key"))?;
        if !offered {
            writer.write_all(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")?;
            return Err(invalid("the client did not offer the subprotocol"));
        }
        let response = format!(
            "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\
             Sec-WebSocket-Accept: {}\r\nSec-WebSocket-Protocol: {protocol}\r\n\r\n",
            accept_key(&key)
        );
        writer.write_all(response.as_bytes())?;
        writer.flush()?;
        Ok(Self {
            reader: BufReader::new(reader),
            writer,
            role: Role::Server,
        })
    }

    pub fn role(&self) -> Role {
        self.role
    }

    fn read_frame(&mut self) -> io::Result<Frame> {
        let mut h = [0u8; 2];
        self.reader.read_exact(&mut h)?;
        if h[0] & 0x70 != 0 {
            return Err(invalid("reserved bits set (no extension was negotiated)"));
        }
        let fin = h[0] & 0x80 != 0;
        let opcode = h[0] & 0x0f;
        let masked = h[1] & 0x80 != 0;
        // A client must mask, a server must not (RFC 6455 section 5.1).
        if masked != (self.role == Role::Server) {
            return Err(invalid("wrong masking for this end of the connection"));
        }
        let len = match h[1] & 0x7f {
            126 => {
                let mut b = [0u8; 2];
                self.reader.read_exact(&mut b)?;
                u64::from(u16::from_be_bytes(b))
            }
            127 => {
                let mut b = [0u8; 8];
                self.reader.read_exact(&mut b)?;
                u64::from_be_bytes(b)
            }
            n => u64::from(n),
        };
        if len > MAX_MESSAGE as u64 {
            return Err(invalid("message over 1 MiB"));
        }
        let key = if masked {
            let mut k = [0u8; 4];
            self.reader.read_exact(&mut k)?;
            Some(k)
        } else {
            None
        };
        let mut payload = vec![0u8; len as usize];
        self.reader.read_exact(&mut payload)?;
        if let Some(k) = key {
            for (i, b) in payload.iter_mut().enumerate() {
                *b ^= k[i % 4];
            }
        }
        if opcode >= 0x8 && (!fin || payload.len() > 125) {
            return Err(invalid("a control frame is fragmented or over 125 bytes"));
        }
        Ok(Frame {
            fin,
            opcode,
            payload,
        })
    }

    /// The next complete message. Answers ping with pong and a close with a
    /// close (both best effort) without returning them.
    pub fn read_message(&mut self) -> io::Result<Message> {
        let mut kind = 0u8;
        let mut buf: Vec<u8> = Vec::new();
        loop {
            let f = self.read_frame()?;
            match f.opcode {
                OP_CLOSE => {
                    let _ = self
                        .writer
                        .write_all(&frame(OP_CLOSE, &f.payload, self.role));
                    return Ok(Message::Close);
                }
                OP_PING => {
                    self.writer
                        .write_all(&frame(OP_PONG, &f.payload, self.role))?;
                    continue;
                }
                OP_PONG => continue,
                OP_TEXT | OP_BINARY => {
                    if kind != 0 {
                        return Err(invalid("a new message began inside a fragmented one"));
                    }
                    kind = f.opcode;
                    buf = f.payload;
                }
                OP_CONT => {
                    if kind == 0 {
                        return Err(invalid("continuation with nothing to continue"));
                    }
                    if buf.len() + f.payload.len() > MAX_MESSAGE {
                        return Err(invalid("message over 1 MiB"));
                    }
                    buf.extend_from_slice(&f.payload);
                }
                _ => return Err(invalid("unknown opcode")),
            }
            if f.fin {
                return Ok(if kind == OP_TEXT {
                    Message::Text(String::from_utf8(buf).map_err(|_| invalid("text is not UTF-8"))?)
                } else {
                    Message::Binary(buf)
                });
            }
        }
    }

    pub fn write_text(&mut self, text: &str) -> io::Result<()> {
        self.writer.write_all(&text_frame(text, self.role))
    }

    /// A close frame; the peer's answer comes back from `read_message`.
    pub fn write_close(&mut self) -> io::Result<()> {
        self.writer.write_all(&frame(OP_CLOSE, &[], self.role))
    }
}

/// A write half several threads share (a reader answering a ping while others
/// send requests). `write_all` holds the lock for the whole buffer, so two
/// frames never interleave: that is why every frame is built whole first.
pub struct SharedWriter<W>(Arc<Mutex<W>>);

impl<W> Clone for SharedWriter<W> {
    fn clone(&self) -> Self {
        Self(Arc::clone(&self.0))
    }
}

impl<W: Write> SharedWriter<W> {
    pub fn new(inner: W) -> Self {
        Self(Arc::new(Mutex::new(inner)))
    }
}

impl<W: Write> Write for SharedWriter<W> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.0
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .write(buf)
    }

    fn write_all(&mut self, buf: &[u8]) -> io::Result<()> {
        self.0
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .write_all(buf)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.0
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .flush()
    }
}
