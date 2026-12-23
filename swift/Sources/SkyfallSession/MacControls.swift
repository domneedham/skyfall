import AppKit
import AudioToolbox
import CoreAudio
import SkyfallCore

// ---------------------------------------------------------------------------
// The Mac's volume, brightness and playback
//
// The volume is set on the output device itself, so it is known whether it
// worked. Brightness goes through the system's own display service, looked up
// at run time: a display that cannot be dimmed from the Mac says so there.
// Playback uses the media keys, which go to whatever app is playing.
// ---------------------------------------------------------------------------

enum MacControls {
    /// One step of the volume keys.
    private static let step: Float = 1.0 / 16

    /// Nil when it worked, else what to tell the person.
    @Sendable static func perform(_ control: MacControl) -> String? {
        switch control {
        case .volumeUp: return changeVolume { $0 + 2 * step }
        case .volumeDown: return changeVolume { $0 - 2 * step }
        case .volume(let percent): return changeVolume { _ in Float(percent) / 100 }
        case .mute: return setMuted(true)
        case .unmute: return setMuted(false)
        case .brightnessUp: return changeBrightness { $0 + 2 * step }
        // The keys can turn a screen black; a voice request should not.
        case .brightnessDown: return changeBrightness { max(min($0, 0.05), $0 - 2 * step) }
        case .brightness(let percent): return changeBrightness { _ in max(0.05, Float(percent) / 100) }
        case .playPause: return mediaKey(16)
        case .nextTrack: return mediaKey(17)
        case .previousTrack: return mediaKey(18)
        case .play(let wanted, let performer): return play(wanted, by: performer)
        }
    }

    // MARK: Music

    /// Asks Music itself, which macOS lets Skyfall do after one question.
    /// Words of the person are arguments and never part of a script.
    private static func music(_ script: String, _ arguments: [String] = []) -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script] + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let reply = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: reply, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    /// Lists of one kind, a line each; the kinds are set apart by a line of "==".
    private static let libraryScript = """
        with timeout of 60 seconds
            tell application "Music"
                set {ln, li} to {name, persistent ID} of every user playlist
                try
                    set {sn, si} to {name, persistent ID} of every subscription playlist
                on error
                    set {sn, si} to {{}, {}}
                end try
                set {n, a, b, g, p} to {name, artist, album, genre, persistent ID} of every track of library playlist 1
            end tell
        end timeout
        set text item delimiters to linefeed
        set out to ""
        repeat with part in {ln & sn, li & si, n, a, b, g, p}
            set out to out & (contents of part as text) & linefeed & "==" & linefeed
        end repeat
        return out
        """

    static func library() -> MusicLibrary? {
        guard let text = music(libraryScript) else { return nil }
        let parts = text.components(separatedBy: "\n==").map { part in
            (part.hasPrefix("\n") ? String(part.dropFirst()) : part).components(separatedBy: "\n")
        }
        guard parts.count >= 7, parts[0].count == parts[1].count,
            parts[2...6].allSatisfy({ $0.count == parts[2].count })
        else { return nil }
        return MusicLibrary(
            playlists: zip(parts[0], parts[1]).map { .init(id: $1, name: $0) },
            tracks: parts[2].indices.map {
                .init(id: parts[6][$0], name: parts[2][$0], artist: parts[3][$0], album: parts[4][$0], genre: parts[5][$0])
            }
        )
    }

    private static func play(_ wanted: String, by performer: String?) -> String? {
        guard let library = library() else {
            return "Skyfall could not read your Music library. Allow Music for Skyfall in System Settings, Privacy & Security, Automation."
        }
        guard let pick = pickMusic(wanted, by: performer, in: library) else {
            let asked = [wanted, performer].compactMap { $0 }.joined(separator: " by ")
            return "\u{201C}\(asked)\u{201D} is not in your Music library."
        }
        let kind: String, id: String
        switch pick {
        case .playlist(let list): (kind, id) = ("playlist", list)
        case .tracks(let ids):
            guard let one = ids.randomElement() else { return "Music has no such song." }
            (kind, id) = ("track", one)
        }
        // Not "kind" or "wanted": inside the tell block Music's own words win.
        let script = """
            on run {pickKind, pickID}
                tell application "Music"
                    if pickKind is "playlist" then
                        play (first playlist whose persistent ID is pickID)
                    else
                        play (first track of library playlist 1 whose persistent ID is pickID)
                    end if
                end tell
                return "ok"
            end run
            """
        return music(script, [kind, id]) == nil ? "Music has \(wanted), but would not play it." : nil
    }

    // MARK: Volume

    private static let noVolume =
        "This Mac can't change the volume of the speakers it is using. Use the buttons on the speakers or display."

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func outputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var property = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &device
        )
        return status == noErr && device != 0 ? device : nil
    }

    private static func isSettable(_ device: AudioDeviceID, _ property: inout AudioObjectPropertyAddress) -> Bool {
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &property)
            && AudioObjectIsPropertySettable(device, &property, &settable) == noErr && settable.boolValue
    }

    private static func changeVolume(_ change: (Float) -> Float) -> String? {
        guard let device = outputDevice() else { return "This Mac has no sound output." }
        var property = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard isSettable(device, &property) else { return noVolume }
        var volume = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &volume) == noErr else { return noVolume }
        var wanted = Float32(min(1, max(0, change(volume))))
        guard AudioObjectSetPropertyData(device, &property, 0, nil, size, &wanted) == noErr else { return noVolume }
        // As with the keys: turning the sound up or down also unmutes it.
        if wanted > 0 { _ = setMuted(false) }
        return nil
    }

    private static func setMuted(_ muted: Bool) -> String? {
        guard let device = outputDevice() else { return "This Mac has no sound output." }
        var property = address(kAudioDevicePropertyMute)
        guard isSettable(device, &property) else { return noVolume }
        var value = UInt32(muted ? 1 : 0)
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(device, &property, 0, nil, size, &value) == noErr ? nil : noVolume
    }

    // MARK: Brightness

    private static func changeBrightness(_ change: (Float) -> Float) -> String? {
        let failure = "The brightness of this display can't be changed from the Mac. Use the buttons on the display."
        guard let service = dlopen(
            "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY
        ),
            let canChange = dlsym(service, "DisplayServicesCanChangeBrightness"),
            let get = dlsym(service, "DisplayServicesGetBrightness"),
            let set = dlsym(service, "DisplayServicesSetBrightness")
        else { return failure }
        typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool
        typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
        let display = CGMainDisplayID()
        var now = Float(0)
        guard unsafeBitCast(canChange, to: CanChange.self)(display),
            unsafeBitCast(get, to: Get.self)(display, &now) == 0,
            unsafeBitCast(set, to: Set.self)(display, min(1, max(0, change(now)))) == 0
        else { return failure }
        return nil
    }

    // MARK: Playback

    /// A media key, down and up. The codes are NX_KEYTYPE_PLAY, _NEXT and
    /// _PREVIOUS from IOKit's ev_keymap.h.
    private static func mediaKey(_ key: Int) -> String? {
        for state in [0xA, 0xB] {
            let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: key << 16 | state << 8, data2: -1
            )?.cgEvent
            guard let event else { return "The media keys are not available." }
            event.setIntegerValueField(.eventSourceUserData, value: SKYFALL_EVENT_TAG)
            event.post(tap: .cghidEventTap)
        }
        return nil
    }
}
