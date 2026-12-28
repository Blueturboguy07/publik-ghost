//! A fake iPhone on localhost breaks the connection in each step, with a good
//! saved pairing. Only a real refusal may have the code "pairing": the app
//! deletes the saved pairing when it gets that code.
//!
//! One test in its own file: `cut_by_ios` closes all sockets of the process.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::fd::AsRawFd;
use std::sync::mpsc;
use std::time::{Duration, Instant};

use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use idevice::remote_pairing::RpPairingFile;
use serde_json::{Value, json};

#[derive(Debug, Clone, Copy, PartialEq)]
enum Fault {
    Close,
    Reset,
    Silent,
    /// iOS cuts the sockets of an app that it suspends in the background.
    #[cfg(target_os = "macos")]
    CutByIos,
    /// The TLV error that a device sends for a pairing that it does not know.
    Refuse,
    /// The event "pairingRejectedWithError".
    Reject,
}

const STEPS: [&str; 4] = ["handshake", "verify 1", "verify 2", "open tunnel"];
/// Longer than each time limit of the core for a step.
const PATIENCE: Duration = Duration::from_secs(9);

fn receive(stream: &mut TcpStream) -> Option<Value> {
    let mut head = [0u8; 11];
    stream.read_exact(&mut head).ok()?;
    assert_eq!(&head[..9], b"RPPairing");
    let mut body = vec![0u8; u16::from_be_bytes([head[9], head[10]]) as usize];
    stream.read_exact(&mut body).ok()?;
    serde_json::from_slice(&body).ok()
}

fn reply(stream: &mut TcpStream, value: Value) {
    let body = json!({"message": {"plain": {"_0": value}}, "originatedBy": "device", "sequenceNumber": 0});
    let body = body.to_string();
    let mut frame = b"RPPairing".to_vec();
    frame.extend((body.len() as u16).to_be_bytes());
    frame.extend(body.as_bytes());
    let _ = stream.write_all(&frame);
}

fn reply_tlv(stream: &mut TcpStream, tlv: &[u8]) {
    reply(stream, json!({"event": {"_0": {"pairingData": {"_0": {"data": B64.encode(tlv)}}}}}));
}

fn reset(stream: TcpStream) {
    let linger = libc::linger { l_onoff: 1, l_linger: 0 };
    unsafe {
        libc::setsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_LINGER,
            (&raw const linger).cast(),
            size_of::<libc::linger>() as u32,
        );
    }
}

#[cfg(target_os = "macos")]
fn cut_sockets() {
    unsafe extern "C" {
        fn pid_shutdown_sockets(pid: i32, level: i32) -> i32;
    }
    let result = unsafe { pid_shutdown_sockets(std::process::id() as i32, 2) };
    assert_eq!(result, 0);
}

/// Answers correctly until `step`, then breaks. Returns after the client is gone.
fn fake_iphone(listener: TcpListener, step: usize, fault: Fault) {
    let mut stream = listener.accept().unwrap().0;
    for now in 0..=step {
        if receive(&mut stream).is_none() {
            return;
        }
        if now < step {
            match now {
                0 => reply(&mut stream, json!({"response": {"_1": {"handshake": {"_0": {}}}}})),
                1 => {
                    let mut tlv = vec![6, 1, 2, 3, 32, 9];
                    tlv.extend([0u8; 31]);
                    reply_tlv(&mut stream, &tlv);
                }
                _ => reply_tlv(&mut stream, &[6, 1, 4]),
            }
        }
    }
    match fault {
        Fault::Close => {}
        Fault::Reset => reset(stream),
        Fault::Silent => while receive(&mut stream).is_some() {},
        #[cfg(target_os = "macos")]
        Fault::CutByIos => {
            // The client must wait for the answer first.
            std::thread::sleep(Duration::from_millis(100));
            cut_sockets();
        }
        Fault::Refuse | Fault::Reject => {
            if fault == Fault::Refuse {
                reply_tlv(&mut stream, &[6, 1, 4, 7, 1, 2]);
            } else {
                reply(&mut stream, json!({"event": {"_0": {"pairingRejectedWithError": {}}}}));
            }
            // iOS 27 then resets a pairing request that comes from the app.
            while let Some(message) = receive(&mut stream) {
                if message.to_string().contains("setupManualPairing") {
                    return reset(stream);
                }
            }
        }
    }
}

fn attempt(step: usize, fault: Fault) -> (String, String) {
    let dir = std::env::temp_dir().join(format!("ghostcore-faults-{}-{step}-{fault:?}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let pairing = dir.join("pairing.plist");
    std::fs::write(&pairing, RpPairingFile::generate("publik ghost").to_bytes()).unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    std::thread::spawn(move || fake_iphone(listener, step, fault));

    let (sender, receiver) = mpsc::channel();
    std::thread::spawn(move || {
        let result = ghostcore::connect(pairing.to_str().unwrap(), "127.0.0.1", port, dir.to_str().unwrap());
        let _ = std::fs::remove_dir_all(&dir);
        let _ = sender.send(result);
    });
    match receiver.recv_timeout(PATIENCE) {
        Ok(result) => {
            let error = result.unwrap_err();
            (error.code.to_string(), error.message)
        }
        Err(_) => ("(none)".into(), format!("no answer after {} s", PATIENCE.as_secs())),
    }
}

#[test]
fn only_a_real_refusal_costs_the_saved_pairing() {
    let mut cases = Vec::new();
    for step in 0..STEPS.len() {
        cases.extend([(step, Fault::Close), (step, Fault::Reset), (step, Fault::Silent)]);
        #[cfg(target_os = "macos")]
        cases.push((step, Fault::CutByIos));
    }
    for step in [1, 2] {
        cases.extend([(step, Fault::Refuse), (step, Fault::Reject)]);
    }

    let mut wrong = 0;
    for (step, fault) in cases {
        let started = Instant::now();
        let (code, message) = attempt(step, fault);
        let expected = if matches!(fault, Fault::Refuse | Fault::Reject) { "pairing" } else { "dropped" };
        let deleted = if code == "pairing" { "DELETED" } else { "kept" };
        let mark = if code == expected { "ok   " } else { "WRONG" };
        wrong += (code != expected) as u32;
        println!(
            "{mark} {:<11} {:<8} -> {code:<8} pairing {deleted:<7} {:>4.1} s  {message}",
            STEPS[step],
            format!("{fault:?}"),
            started.elapsed().as_secs_f32()
        );
    }
    assert_eq!(wrong, 0, "wrong codes");
}
