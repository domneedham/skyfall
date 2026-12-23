# iPhone remote (this fork)

- `remote/`: shared package. Pairing link, messages, TLS 1.2 pre-shared-key connection, signed approvals.
- `swift/Sources/SkyfallPhone/`: the Mac's server (port 47823, off by default), screen pictures, saved pairing.
- `swift/Sources/SkyfallApp/Phone.swift`: Settings › iPhone.
- `ios/`: the iPhone app. `project.yml` is the source; run `xcodegen` in `ios/` after adding files.

## Rules

- Only a phone with the pairing code can connect, and the first one is pinned by its public key.
- Allowing an app or confirming a risky step takes a signature over exactly the question shown, made by a
  Secure Enclave key that needs Face ID or the passcode. A typed "yes" from the phone does not count.
- While the Mac is locked, no picture is sent and no request is taken.
- The screen goes straight to the phone. For use away from home, run Tailscale on both.

## Files on another drive

`~/Library/Application Support/Skyfall/models` and `~/Library/Caches/coreai-cache` may be links to
folders on another drive. The second holds what macOS compiles from the model (over 1 GB).

## Build

    # Needs Python 3.11 or later on PATH as python3
    scripts/fetch_runtime.sh
    scripts/build_app.sh --release
    cd remote && swift test
    cd ../swift && swift test --filter PhoneTests
    cd ../ios && xcodegen && open SkyfallRemote.xcodeproj
