# Teams CLI for macOS

> [!IMPORTANT]
> **UNOFFICIAL PROJECT — NOT AFFILIATED WITH MICROSOFT.**
> This is an independent project. It is not developed, endorsed, sponsored, or
> supported by Microsoft. It is not a Microsoft product or an official Microsoft
> Teams integration.

Read and control your microphone, camera, and raised hand in the Microsoft Teams
desktop app, or leave your active call. The CLI uses macOS Accessibility and
reports Teams' UI state; it does not measure audio/video capture or delivery to
other participants.

## Install with Homebrew

Requires macOS 13+ and [Homebrew](https://brew.sh). Install from the custom
[`dzanotto/tap`](https://github.com/dzanotto/homebrew-tap) tap:

```sh
brew tap dzanotto/tap
brew install dzanotto/tap/teams-cli
teams-cli --help
```

The formula installs a prebuilt executable, so Swift is not required.
Grant [Accessibility permission](#accessibility-permission) to your terminal or
launcher before using the CLI.

## Download a release

Download an archive and `SHA256SUMS` from
[GitHub Releases](https://github.com/dzanotto/teams-cli/releases):

- `teams-cli-vX.Y.Z-macos-arm64.tar.gz` for Apple Silicon.
- `teams-cli-vX.Y.Z-macos-x86_64.tar.gz` for Intel.

In the download directory, run `shasum -a 256 --check --ignore-missing SHA256SUMS`
and confirm your archive is reported as `OK`. Extract the archive and run
`./teams-cli --help` from the extracted directory, or move `teams-cli` to a
directory on your `PATH`. The archives require macOS 13+; Swift is only needed
when building from source. Each archive contains only `teams-cli` and `LICENSE`
inside its versioned directory. Usage and installation documentation is available
in this repository.

Release binaries are not Developer ID signed or notarized. Accessibility access
is still required as described below.

## Build and run

Requires macOS 13+ and Swift 6+ (Xcode or Command Line Tools). There are no
third-party dependencies. From the repository root:

```sh
swift build -c release
.build/release/teams-cli --help
```

The executable is written to `.build/release/teams-cli`. Use that path in place of
`teams-cli` in the command reference below, or invoke it by absolute path from another
directory.

Ordinary source builds report `teams-cli dev` with `--version`, even from a tagged
checkout. To embed a release version, use the build script described in
[the release procedure](docs/releases.md#check-packaging-locally).

## Accessibility permission

The terminal or launcher running the CLI must have macOS Accessibility access.
In **System Settings → Privacy & Security → Accessibility**, enable your terminal
app or launcher. If macOS attributes the request to the executable instead, add
the absolute path to `teams-cli` using the `+` control.

On macOS versions that limit this access to selected applications, allow both
`Microsoft Teams.app` and the app that hosts its call controls,
`Microsoft Teams.app/Contents/Helpers/Microsoft Teams WebView.app`. With only the
first, commands report `inspection_incomplete`.

The CLI checks permission without prompting or opening System Settings. Rebuilding
or moving a directly authorized executable, or changing its launcher, may require
granting access again. Sandboxed runners may prevent access to other applications;
run from a normal terminal in your logged-in desktop session. The program does
not request administrator privileges, microphone access, or screen recording.

## Command reference

All Teams commands below support `--json`. Only status commands support `--window N`.
Microphone and camera toggles also support [`--timings`](#timing-diagnostics).

| Command | Behavior |
| --- | --- |
| `teams-cli mic status` | Read microphone state: `muted` or `unmuted` |
| `teams-cli mic mute` | Mute the microphone |
| `teams-cli mic unmute` | Unmute the microphone |
| `teams-cli mic toggle` | Request the opposite microphone state |
| `teams-cli camera status` | Read camera state: `on` or `off` |
| `teams-cli camera on` | Turn the camera on |
| `teams-cli camera off` | Turn the camera off |
| `teams-cli camera toggle` | Request the opposite camera state |
| `teams-cli hand status` | Read your own hand state: `raised` or `lowered` |
| `teams-cli hand raise` | Raise your own hand, or succeed without pressing if already raised |
| `teams-cli hand lower` | Lower your own hand, or succeed without pressing if already lowered |
| `teams-cli hand toggle` | Request the opposite state for your own hand |
| `teams-cli call end` | Leave your active call; report `ended` after verification |

`--help` and `-h` work on their own, after a command group, or after a complete
command, for example `teams-cli hand --help` or `teams-cli hand status --help`.

`teams-cli --version` prints the embedded build version, for example
`teams-cli 0.1.2`, followed by a newline. Ordinary source builds print `teams-cli dev`.
Use `--version` on its own; combining it with commands, `--json`, or other flags
returns exit code `64`. Help and version exit with code `0`, leave stderr empty,
and work without Teams running or Accessibility permission.

```sh
teams-cli mic status --json
teams-cli camera off
teams-cli hand toggle --json
```

## Selecting a call window

Calls on hold are excluded and listed in JSON as `excluded_windows` with reason
`on_hold`. A Resume control identifies a held call; a muted or disabled microphone
alone does not. If all detected calls are held, the result is `unknown` with reason
`all_calls_on_hold`, including when explicitly selecting a held window.

When Teams shows a compact preview alongside the full meeting window, the CLI uses
the full window and lists the preview in `excluded_windows` with reason
`call_preview`. It recognizes the two windows by their Accessibility controls.
If the preview is the only non-held call surface, or you select the preview with
`--window`, the result is `unknown` with reason `only_call_preview`.
Unrecognized pairs and multiple full call windows remain ambiguous.

Multiple remaining call windows produce `ambiguous`; the CLI never silently
chooses the first. For status reads, use an index from the JSON output:

```sh
teams-cli mic status --json
teams-cli mic status --json --window 1
```

Indices are 1-based positions in Teams' current Accessibility window list. They
can change when windows open, close, or reorder, so refresh the output before
selecting one. Actions do not accept `--window` and require exactly one non-held
call. Conflicting controls within a window can also produce `ambiguous`.

## Action behavior

Microphone, camera, and hand actions require a recognized state. Commands requesting
a specific state succeed without pressing when that state is already present,
even if the button is disabled (`changed: false`, `action_attempted: false`).

A toggle requests the opposite of the first confirmed state and keeps that target
through subsequent checks. If another actor reaches it before the pre-press read,
the command succeeds without pressing; a later change detected at dispatch causes
refusal. Each invocation reads the current state again, so toggle is not idempotent.

All actions share these rules:

- Recheck the Teams process, target window, control identity, and press capability
  before acting. Dispatch at most one `AXPress` and require two consecutive
  verification observations before reporting a change. Camera verification also
  waits for its control to become ready after startup.
- Serialize actions with a per-user process lock. A concurrent action returns
  `command_in_progress` without waiting or pressing.
- Temporarily enable `AXEnhancedUserInterface` when its known original value is
  false, then verify restoration for the same Teams process. Unavailable setup or
  unverified cleanup is a failure. Status commands do not write this attribute.
- Bound sampling and verification. The shared action sampling budget is eight
  seconds; setup, cleanup, and in-flight Accessibility calls can add overhead.
- Never retry an uncertain press or automatically restore the previous state.
  Inspect status and the situation before issuing another command.

The CLI does not activate Teams, raise windows, inject keyboard/mouse input, or
restore focus. Microphone, camera, and hand actions require preserved focus:
missing focus evidence or an observed change causes refusal before dispatch or
an unverified result afterward. Monitoring is best effort and cannot guarantee
that a Teams version will never shift focus during a press.

When macOS denies Accessibility access to the foreground application, for example
because the launcher may only control Teams, these actions compare the foreground
application instead of its focused window. `focus_unchanged` then does not cover
switching between windows of that application.

Microphone and camera actions wait 50 ms before each verification read, capped by
the remaining eight-second sampling budget. Both initial discovery reads,
dispatch, waits, and verification share that deadline; verification does not start
a new budget after pressing. Success still requires two consecutive complete
observations, and camera observations must also report a ready control. Reads
returning at or after the deadline cannot confirm success. Hand and call-end
use 150 ms waits and bounded sample counts.

Fresh checks and locking reduce races, but another user or controller can still
change Teams between a check and a press. Reused Accessibility objects also cannot
prove a meeting's identity.

### Leaving a call

`teams-cli call end` leaves your participation using the Leave button. It does not
choose "End meeting for all", resume held calls, or dismiss confirmation dialogs.
It requires one recognized, enabled Leave control in one non-held call.

Focus changes are allowed for this command: Teams may bring its main window
forward when the call closes. `focus_unchanged` is reported when available, but
changed or unavailable focus evidence does not invalidate a verified call end.

To report `ended`, two consecutive complete scans must show that the pinned call
window disappeared, the same Teams process still has another inspectable window,
and no non-held call controls remain. Missing controls alone, an empty window list,
or no call at startup do not establish completion. A call hosted in a window that
stays open after leaving may end in Teams while the CLI returns an unverified result.

## Output and exit codes

For Teams commands, text output is one status word on stdout, with diagnostics on
stderr. With `--json`, stdout is one JSON object. The state key is `microphone`, `camera`,
`hand`, or `call`; results also contain `windows`, `excluded_windows`, and a
`reason` for inconclusive or failed outcomes.

Example for multiple call windows (indices and states are illustrative):

```json
{
  "excluded_windows": [],
  "focus_unchanged": true,
  "microphone": "ambiguous",
  "reason": "multiple_call_windows",
  "windows": [
    { "state": "muted", "window": 1 },
    { "state": "unmuted", "window": 2 }
  ]
}
```

For status reads, `focus_unchanged` compares the foreground application and focused
window before and after inspection. It is omitted when either window cannot be
inspected. This endpoint comparison does not detect every intervening focus change;
a user switching windows during the read can make it `false`.

Action results add:

| Field | Meaning |
| --- | --- |
| `action` | `mute`, `unmute`, `toggle`, `on`, `off`, `raise`, `lower`, or `end` |
| `success` | Requested outcome and cleanup verified, with focus preserved for microphone, camera, and hand actions |
| `action_attempted` | An `AXPress` was dispatched or may have been dispatched |
| `changed` | `false` for a no-op/refusal, `true` after verified change, `null` when an attempted action's outcome is uncertain |

Successful call end reports `call: ended` and `success: true`. An uncertain
attempt reports `call: unknown`, `success: false`, and `changed: null`.
Per-window states in an `inspection_incomplete` result are partial observations,
not a definitive overall status.

| Code | Output | Meaning |
| --- | --- | --- |
| 0 | `muted` / `unmuted` / `on` / `off` / `raised` / `lowered` / `ended` | A recognized control state or verified call end |
| 0 | Help text / `teams-cli <version>` | Help or version requested |
| 2 | `unknown` / `ambiguous` | Inconclusive read or multiple possible controls |
| 3 | `permission_denied` | Accessibility permission unavailable |
| 4 | `not_running` | Teams was not found after the permission check |
| 5 | `unknown` | Accessibility communication failed |
| 6 | `unknown` / `ambiguous` | Action refused, busy, or outcome/focus not verified |
| 64 | Usage on stderr | Invalid command or options |

## Timing diagnostics

Add `--timings` to a microphone or camera toggle when investigating latency:

```sh
teams-cli mic toggle --json --timings
teams-cli camera toggle --json --timings
```

These commands perform real toggles. The flag preserves normal action behavior,
stdout, and exit codes, and writes a JSON timing trace to stderr after cleanup.
Only microphone and camera toggles accept `--timings`.

See the [diagnostics guide](docs/diagnostics.md) for trace fields, measurement
boundaries, and discovery audits.

## Compatibility and limitations

- Microphone and camera discovery supports calls in separate windows. It skips
  content inside a recognized Teams main window and can miss an embedded call
  toolbar there. See the [layout audit](docs/diagnostics.md#audit-a-teams-layout)
  when checking a different Teams layout.
- Uses observed Teams UI identifiers through Apple's Accessibility API. Teams
  updates can change or hide these controls; this is not a supported Microsoft
  control API. The CLI makes no network requests and does not log chat/meeting text.
- English microphone and camera labels were verified locally. Italian mappings
  are unit-tested but have not been verified against an Italian Teams installation.
  Call end recognizes `Leave`, `Hang up`, `Esci`, and `Abbandona`, including supported
  shortcut suffixes. Unrecognized labels produce `unknown` or action refusal.
- Hand state comes from your own video tile's English Accessibility description,
  alongside the hand and call controls. The button's action description can remain
  stale and is not state evidence. Missing, hidden, localized, or unrecognized tiles
  produce `unknown`; duplicate matching tiles produce `ambiguous`. Camera-off tile
  descriptions are unit-tested but have not been verified live. Tile descriptions
  and other participants' names are not included in output.
- The CLI does not open menus to reveal hidden controls. Missing controls and
  incomplete scans produce `unknown`, never an assumption that media is off or a
  call has ended. Live checks covered status reads with the compact preview visible.
  Actions on minimized meetings and cold startup after restarting Teams still lack
  live validation.

## Testing

Run the automated tests from the repository root:

```sh
swift test
```

XCTest suites use fake backends and scripted observations to cover classification,
state transitions, races, focus checks, cleanup, and uncertain outcomes. Automated
tests do not establish compatibility with every Teams version. See
[Repository Guidelines](AGENTS.md) for contribution conventions.

### Teams compatibility

After a Teams update, run the read-only compatibility check from this checkout:

```sh
bash scripts/check-teams-compatibility.sh --language en
```

Keep the Teams main window open, join one non-held call, and leave your own video
tile visible. Run from a terminal with Accessibility permission and keep focus
still. The check never presses controls or activates Teams. A pass applies to
this checkout's discovery behavior; it does not verify live actions or an
independently installed CLI binary.

See the [compatibility-check guide](docs/compatibility.md) for result interpretation
and the optional Accessibility setup mode.

### Local mutation testing

```sh
bash scripts/mutation-test.sh
```

Requires Apple Silicon macOS 15+, Python 3.9+, and a working Swift/Xcode toolchain.
The source scope and mutation operators are configured in
[`scripts/mutation-test.json`](scripts/mutation-test.json). See the
[mutation-testing guide](docs/mutation-testing.md) for runner details.

## CI and releases

GitHub Actions runs the automated tests, a release build, CLI help and version,
and an archive smoke check on pull requests and pushes to `main`, using native Apple Silicon and
Intel macOS runners with Xcode 16.4. This does not validate live Teams behavior or
runtime compatibility with every supported macOS version.
Manual CI and mutation runs can select a self-hosted ARM64 runner; see the
[CI runner guide](docs/ci.md) for setup and usage.

Pushing a stable version tag such as `v0.1.0` runs the same checks on the tagged
commit and publishes both archives, `SHA256SUMS`, and generated release notes to
GitHub Releases. The tag's version is embedded in each executable, and packaging
checks that the binary and extracted archive report that version. See
[the release procedure](docs/releases.md) for exact commands and recovery instructions.
