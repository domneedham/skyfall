# iPhone remote (this fork)

- `remote/`: shared package. Pairing link, messages, TLS 1.2 pre-shared-key connection, signed approvals.
- `swift/Sources/SkyfallPhone/`: the Mac's server (port 47823, off by default), screen video, mouse and
  keyboard from the phone, saved pairing.
- `swift/Sources/SkyfallApp/Phone.swift`: Settings › iPhone.
- `ios/`: the iPhone app. `project.yml` is the source; run `xcodegen` in `ios/` after adding files.

## Rules

- Only a phone with the pairing code can connect, and the first one is pinned by its public key.
- Allowing an app or confirming a risky step takes a signature over exactly the question shown, made by a
  Secure Enclave key that needs Face ID or the passcode. A typed "yes" from the phone does not count.
- Mouse and keyboard need a signature too, over a random challenge of that connection: Face ID once per
  connection, and again after the app was in the background.
- What the phone clicks and types carries Skyfall's event tag, so it cannot press Allow or Confirm on
  Skyfall's own card at the Mac.
- Using the mouse or keyboard from the phone stops a request that is working.
- While the Mac is locked, no picture is sent, and no request, click or key is taken.
- macOS locks an idle Mac when its screen saver starts or its display sleeps. That is held off while a phone
  is connected, and always with Settings › iPhone › Don't lock when idle (off by default). The phone cannot
  unlock a locked Mac.
- Both ends must have the same `Remote.version`: update the Mac and the phone together.
- The screen goes straight to the phone. For use away from home, run Tailscale on both.

## Video

HEVC, at most 30 pictures a second, 1920 pixels wide, and 3840 when zoomed in or in full screen. The phone
acknowledges every packet and the Mac keeps at most four on the way, so a slow network shows fewer pictures,
not late ones.

## On the phone

- Shortcuts and recent requests are stored on the phone only.
- Siri, the Action button and the Shortcuts app: Talk to My Mac, Ask My Mac, Run Mac Shortcut. Each opens
  the app, because only an open app may connect.
- Notifications are local. After leaving the app during a request, iOS keeps the connection for about 30
  seconds; what ends later is not announced. Longer needs Apple's push service.
- `defaults write com.domneedham.skyfall.phone demo idle|busy|question|control` in a simulator shows a debug
  build without a Mac.

## Files on another drive

`~/Library/Application Support/Skyfall/models` and `~/Library/Caches/coreai-cache` may be links to
folders on another drive. The second holds what macOS compiles from the model (over 1 GB).

## Build

    # Needs Python 3.11 or later on PATH as python3
    scripts/fetch_runtime.sh
    scripts/build_app.sh --release
    cd remote && swift test
    cd ../swift && swift test --filter 'PhoneTests|VideoTests'
    cd ../ios && xcodegen && open SkyfallRemote.xcodeproj
