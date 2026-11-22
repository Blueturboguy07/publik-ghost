//! Mac-side helper, run one time with the iPhone on USB: reads the pairing
//! record this Mac already has for the phone, turns on wireless lockdown,
//! and writes the record to a file for publik ghost.

use idevice::IdeviceService;
use idevice::lockdown::LockdownClient;
use idevice::usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection};

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let out = std::env::args().nth(1).expect("usage: ghost-pair <output.plist>");
    let mut mux = UsbmuxdConnection::default().await.expect("usbmuxd");
    let device = mux
        .get_devices()
        .await
        .expect("devices")
        .into_iter()
        .find(|d| d.connection_type == Connection::Usb)
        .expect("no iPhone on USB");
    let mut pairing = mux.get_pair_record(&device.udid).await.expect("pair record");

    let provider = device.to_provider(UsbmuxdAddr::default(), "publik-ghost");
    let mut lockdown = LockdownClient::connect(&provider).await.expect("lockdown");
    lockdown.start_session(&pairing).await.expect("session");
    lockdown
        .set_value("EnableWifiDebugging", (out != "--off").into(), Some("com.apple.mobile.wireless_lockdown"))
        .await
        .expect("wireless lockdown");

    if out == "--off" {
        println!("off {}", device.udid);
        return;
    }
    pairing.udid = Some(device.udid.clone());
    std::fs::write(&out, pairing.serialize().expect("serialize")).expect("write");
    println!("ok {}", device.udid);
}
