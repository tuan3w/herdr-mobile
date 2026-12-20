//! RFC 6455 framing as rex's control socket needs it, through a real socket pair.

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::thread;
use wsio::{accept_key, text_frame, Message, Role, Ws, MAX_MESSAGE};

const PROTO: &str = "rex.control.v1";

type Halves = Ws<UnixStream, UnixStream>;

/// A handshaken pair plus a raw handle on the server side for hand-made frames.
fn pair() -> (Halves, Halves, UnixStream) {
    let (c, s) = UnixStream::pair().expect("pair");
    let raw = s.try_clone().expect("clone");
    let server = thread::spawn({
        let (r, w) = (s.try_clone().expect("clone"), s);
        move || Ws::accept(r, w, PROTO).expect("accept")
    });
    let client =
        Ws::connect(c.try_clone().expect("clone"), c, "/api/control", PROTO).expect("connect");
    (client, server.join().expect("server thread"), raw)
}

#[test]
fn rfc_6455_handshake_vector() {
    // RFC 6455 section 1.3.
    assert_eq!(
        accept_key("dGhlIHNhbXBsZSBub25jZQ=="),
        "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
    );
}

#[test]
fn text_round_trips_at_every_length_boundary() {
    let (mut client, mut server, _raw) = pair();
    for n in [0usize, 125, 126, 65535, 65536] {
        let text = "x".repeat(n);
        // Both ends write and read: a big frame fills the socket buffer, so the
        // echo runs on its own thread.
        let echo = thread::scope(|scope| {
            let h = scope.spawn(|| {
                let m = server.read_message().expect("server read");
                if let Message::Text(t) = &m {
                    server.write_text(t).expect("server write");
                }
                m
            });
            client.write_text(&text).expect("client write");
            let back = client.read_message().expect("client read");
            (h.join().expect("join"), back)
        });
        assert_eq!(echo.0, Message::Text(text.clone()), "server saw {n}");
        assert_eq!(echo.1, Message::Text(text), "client saw {n}");
    }
}

#[test]
fn a_fragmented_message_is_joined() {
    let (mut client, _server, mut raw) = pair();
    // text "hel" (fin=0) then continuation "lo" (fin=1), unmasked as a server sends.
    raw.write_all(&[0x01, 3, b'h', b'e', b'l', 0x80, 2, b'l', b'o'])
        .expect("write");
    assert_eq!(
        client.read_message().expect("read"),
        Message::Text("hello".into())
    );
}

#[test]
fn a_message_over_one_mib_is_rejected() {
    let (mut client, _server, mut raw) = pair();
    let big = "a".repeat(MAX_MESSAGE + 1);
    let writer = thread::spawn(move || {
        let _ = raw.write_all(&text_frame(&big, Role::Server));
    });
    let err = client.read_message().expect_err("over the limit");
    assert_eq!(err.kind(), std::io::ErrorKind::InvalidData);
    drop(client);
    let _ = writer.join();
}

#[test]
fn exactly_one_mib_is_accepted() {
    let (mut client, _server, mut raw) = pair();
    let text = "a".repeat(MAX_MESSAGE);
    let sent = text.clone();
    let writer = thread::spawn(move || raw.write_all(&text_frame(&sent, Role::Server)));
    assert_eq!(client.read_message().expect("read"), Message::Text(text));
    writer.join().expect("join").expect("write");
}

#[test]
fn ping_is_answered_with_pong_and_the_next_message_still_arrives() {
    let (mut client, _server, mut raw) = pair();
    raw.write_all(&[0x89, 2, b'h', b'i']).expect("ping");
    raw.write_all(&text_frame("after", Role::Server))
        .expect("text");
    assert_eq!(
        client.read_message().expect("read"),
        Message::Text("after".into())
    );
    // The pong is a masked client frame (0x8A) echoing the payload.
    let mut head = [0u8; 6];
    raw.read_exact(&mut head).expect("pong header");
    assert_eq!(head[0], 0x8A);
    assert_eq!(head[1], 0x80 | 2);
    let mut body = [0u8; 2];
    raw.read_exact(&mut body).expect("pong body");
    let unmasked: Vec<u8> = body
        .iter()
        .enumerate()
        .map(|(i, b)| b ^ head[2 + i % 4])
        .collect();
    assert_eq!(unmasked, b"hi");
}

#[test]
fn a_close_frame_ends_the_stream() {
    let (mut client, _server, mut raw) = pair();
    raw.write_all(&[0x88, 2, 0x03, 0xE8]).expect("close");
    assert_eq!(client.read_message().expect("read"), Message::Close);
}

#[test]
fn a_masked_frame_from_a_server_is_refused() {
    let (mut client, _server, mut raw) = pair();
    raw.write_all(&text_frame("x", Role::Client))
        .expect("write");
    assert!(client.read_message().is_err());
}

#[test]
fn a_handshake_that_selects_another_subprotocol_fails() {
    let (c, s) = UnixStream::pair().expect("pair");
    let server = thread::spawn(move || {
        let r = s.try_clone().expect("clone");
        Ws::accept(r, s, "other.v1").map(|_| ())
    });
    let err = Ws::connect(c.try_clone().expect("clone"), c, "/api/control", PROTO)
        .err()
        .expect("must fail");
    assert_eq!(err.kind(), std::io::ErrorKind::InvalidData);
    assert!(server.join().expect("join").is_err());
}

#[test]
fn a_header_value_cannot_smuggle_a_line_break() {
    let (c, _s) = UnixStream::pair().expect("pair");
    let err = Ws::connect(c.try_clone().expect("clone"), c, "/a\r\nX: y", PROTO)
        .err()
        .expect("must fail");
    assert_eq!(err.kind(), std::io::ErrorKind::InvalidInput);
}

#[test]
fn frame_encoding_uses_the_minimal_length_form() {
    // RFC 6455: the shortest length encoding for the size. A frame that
    // falls through to the 64-bit form still decodes, so only byte-exact
    // assertions catch a guard mutant.
    let small = text_frame("hi", Role::Server);
    assert_eq!(&small[..2], &[0x81, 2]);
    let mid = text_frame(&"x".repeat(126), Role::Server);
    assert_eq!(&mid[..4], &[0x81, 126, 0, 126]);
    let big = text_frame(&"x".repeat(65535), Role::Server);
    assert_eq!(&big[..4], &[0x81, 126, 0xFF, 0xFF]);
    let huge = text_frame(&"x".repeat(65536), Role::Server);
    assert_eq!(&huge[..10], &[0x81, 127, 0, 0, 0, 0, 0, 1, 0, 0]);
}

#[test]
fn client_frames_carry_a_fresh_mask_key() {
    let a = text_frame("same", Role::Client);
    let b = text_frame("same", Role::Client);
    assert_eq!(a[1], 0x80 | 4);
    assert_eq!(b[1], 0x80 | 4);
    assert_ne!(&a[2..6], &b[2..6], "mask keys must not repeat");
}
