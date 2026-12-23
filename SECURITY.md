# Security

Skyfall's security story is a boundary, not a service: one Mac, one model,
and no network use except model downloads and update checks. This fork adds one
exception that the person starts: asking Claude, described below.

## The local-only boundary

- **Inference is local.** The model runs in-process through `liblitert-lm.dylib`
  (Apple Neural Engine decode, GPU vision encoder). There is no server, no
  HTTP client and no subprocess on the hot path (this fork runs macOS's own `osascript` when
  asked to play music, to talk to the Music app on this Mac); the only network use is the
  onboarding download of the model files and the update check below.
- **Loopback only.** Anything that could talk to an inference endpoint is
  pinned to loopback or in-process; a non-loopback endpoint is rejected.
- **Nothing leaves the machine.** Screen frames, prompts, transcripts and
  action logs stay on the Mac. In this fork a paired iPhone gets the screen
  over an encrypted link when that is turned on (docs/PHONE.md). The app never appears in its own screen
  captures (both panels are `.sharingType .none`).

## Asking Claude (this fork)

When the local model is stuck, Skyfall can run the installed Claude Code command
(`ClaudeHelp.swift`). What it is given goes to Anthropic.

- **When:** only after a click on Ask Claude or "ask Claude …" (the default), for every
  stuck request if Settings › Models says Automatically, or never.
- **What:** the request, the steps done so far, and the text and control names of the front
  window, again for each step. That can include what is written in documents and messages.
  No pictures, no sound. The action history notes each time.
- **Not sent:** password apps, terminals, System Settings, apps the person blocked, a window
  with a password field, and one whose app or title sounds like banking. That last one goes by a few
  words only and can miss.
- **What comes back** is one step, never a command. Claude runs without tools, settings,
  servers or project files, in an empty folder, and without API keys. The text of a page could
  mislead it, so its steps follow the rules for coding agents: risky ones need a click or Face ID even
  with "Never ask", and so does a web address that could carry text from the screen.

## Permissions

| Permission | Why | If denied |
|---|---|---|
| Accessibility | Walk the frontmost app's AX tree | `--tree-file` fixtures still work; the live tree does not |
| Screen Recording | Capture frames for vision grounding | Vision grounds nothing; the tree path still works |
| Microphone | The voice path (optional) | Typed requests still work |

## Model integrity

- Every downloaded artifact is verified against the SHA-256 pinned in
  `config/models.lock` (onboarding) or `config/runtime.lock` (release builds);
  a mismatch deletes the file and reports.
- The app bundle is Developer ID signed with the hardened runtime and
  notarized; `spctl --assess` + `stapler validate` on a downloaded DMG prove
  the bundle and its ticket (docs/RELEASING.md, "Verifying a downloaded
  build").

## Updates

At launch and once a day the app asks the GitHub API for the list of Skyfall
releases; the request carries nothing about the user, and Settings turns it
off. A click on "Update and Relaunch" downloads the DMG. It is installed only
if it is signed with the same Developer ID team and has the same bundle id as
the running app, and the old version is put back if the new one does not start.

## Confirmation gate

Irreversible words in a task or an element label (`delete`, `submit`,
`empty trash`, …) set `needs_confirmation`; the cascade reports it and never
auto-acts, whatever the confidence. The app asks for a physical click before
such an action, unless the user chose "Never ask" in Settings: that turns off
every confirmation, is off by default and is explained each time it is chosen.

## Reporting

Open an issue, or email the maintainer for anything you would rather not
disclose publicly. Reports about the model boundary (an endpoint that leaves
loopback, a frame that leaves the machine, a download whose checksum is not
verified) are the most interesting ones.