# Validation Notes

Historical evidence from local test sessions. The 2026-10-05 and 2026-10-06 notes
were condensed from the original README. These checks describe the builds tested at
the time; they are not a fresh validation of every subsequent change. Performance
comparisons below retain their original baselines and measurement caveats.
See the [README](../README.md) for current command behavior and how to run tests.

## Live checks and remaining gaps

The environment recorded for the 2026-10-05 checks was macOS 27.0.1 on Apple Silicon
with Teams 26213.1006.5011.1671.

| Area | Recorded evidence | Limits |
| --- | --- | --- |
| Status and call selection | Multiple microphone states returned `ambiguous`; explicit selection and held-call exclusion worked with `focus_unchanged: true`. Camera-on status also excluded the held call. | Cold startup after restarting Teams and minimized-window behavior were not validated. |
| Microphone mute/unmute | A revised build completed both transitions and repeated desired-state no-ops, with verified cleanup and independent final status reads. | Successful action checks used one active call and no held call; held-call filtering had separate read-only and automated evidence. |
| Microphone toggle | User-confirmed manual testing, followed by successful measured live toggles on 2026-10-06. | Timings and outcomes apply to the tested local sessions. |
| Camera on/off and toggle | The user manually tested both features and confirmed they worked. | No automated live camera cycle was recorded. |
| Call end | The user manually tested leaving a call and confirmed it worked. | No automated live call-end test was recorded. |
| Hand status and raise/lower | Diagnostics exposed stale button descriptions; the revised implementation read the own-video indicator. A subsequent independent status read confirmed `lowered`, and the user confirmed revised raise/lower commands worked. | Camera-off tile descriptions had automated coverage only. |
| Hand toggle | Automated toggle coverage, release build, help, and invalid-argument checks passed for the change. | No live hand-toggle actions were run for that change. |

English labels were checked locally. Italian microphone/camera mappings and
supported Leave-label variants had automated coverage; these checks do not
establish compatibility with an Italian Teams installation. Reported media states
reflect Teams' UI, not physical capture or receipt by other participants.

## Diagnostic findings

### Full meeting toolbar without Leave options — 2026-12-11

On Teams 26304.1206.5384.1209, CLI 0.1.7 reported `multiple_call_windows`.
Window 1 exposed the compact preview marker. Window 3 had a Leave button, a
chat button and a video settings menu. Its toolbar omitted the Leave options
menu used for meeting recognition. The revised release build returned
`unmuted` for window 3, excluded window 1 as `call_preview`, and exited 0 with
`focus_unchanged: true` in a read-only microphone status check.

### Compact preview beside a standard meeting window — 2026-12-10

On Teams 26304.1206.5384.1209, CLI 0.1.6 reported windows 1 and 3 as active.
Window 1 had the compact preview marker. Window 3 exposed the meeting toolbar
as expected, but its window subrole was `AXStandardWindow` and it was not minimized.
After recognizing that subrole, the local release build selected window 3 and
excluded window 1 as `call_preview` for microphone, camera, and hand status.
All three read-only checks returned exit 0 and `focus_unchanged: true`.

### Compact meeting preview — 2026-12-09

On Teams 26304.1206.5384.1209, the compact preview and minimized meeting both
exposed microphone, camera, hand and Leave buttons. The installed CLI 0.1.5
returned `multiple_call_windows`. With preview recognition, the local release
build listed window 1 as `call_preview` and selected window 3 for all three
status commands. Each returned exit 0 and `focus_unchanged: true`. Live checks
were read-only. Action targeting and verification used scripted calls in XCTest.

### Popup Leave control — 2026-11-24

On Teams 26289.204.5281.6363, the active call exposed `hangup-button` as
`AXPopUpButton`, while microphone and camera controls remained `AXButton`.
The installed CLI 0.1.4 and the unmodified checkout returned `no_call_controls`:
discovery ignored the popup Leave control, which call selection requires.

After accepting both Leave roles with the exact identifier, the rebuilt release
recognized call window 2. Read-only status commands reported microphone `unmuted`
and camera `on`, both with exit 0 and `focus_unchanged: true`. Hand status still
returned `own_video_missing` (exit 2), reflecting the separately required self-video
tile. No controls were pressed and no enhanced Accessibility setup was performed;
popup Leave action behavior remains unverified live.

The automated suite passed 555 tests, the release build passed, and combined
TeamsCore/TeamsCLI line coverage was 89.88%. Regression tests cover popup discovery,
native role preservation, identifier fallback, adjacent menu exclusion, held and
ambiguous calls, main-shell recognition, final Leave validation, and simulated
presses requiring two closure observations without retrying an unchanged window.

### Microphone press without a verified change

The initial live `mic mute` dispatched one `AXPress`, but the microphone remained
unmuted, also confirmed by the user. The CLI returned exit 6 with
`verification_timeout`, `action_attempted: true`, and `changed: null`. No focus
change was observed and the CLI did not retry.

After temporary enhanced Accessibility setup was added, read-only diagnostics
verified setup and restoration without observed focus changes. On a new call,
a revised build completed `muted` → `unmuted` → `muted` and both no-ops, all with
exit 0, `success: true`, verified cleanup, and `focus_unchanged: true`. Independent
reads confirmed the final microphone and camera states. Both the call and
Accessibility setup had changed between trials, so this did not isolate the cause
of the earlier no-effect press.

### Stale hand-button descriptions

Early hand status used the button's `AXCustomContent` action description. Later
manual testing found successful hand changes with failed CLI verification.
Authorized diagnostics reproduced raise and lower attempts where that description
remained stale through verification and six post-cleanup reads. During lowering,
the own-video raised marker disappeared on the first post-press read, approximately
0.34 seconds after the preflight sample, and stayed absent.

The implementation switched to the own-video indicator for status, preflight,
and verification. A rebuilt release then independently reported `hand: lowered`,
exit 0, and `focus_unchanged: true`; the user confirmed the revised raise/lower
commands worked. Stale descriptions and incomplete scans have regression tests.
The originally reported `inspection_incomplete` failure was not reproduced live;
bounded recovery from incomplete verification scans was tested automatically.
The earlier diagnostic attempts used the superseded implementation.

## Performance measurements — 2026-10-06

### Discovery consolidation

Alternating two-toggle pairs between the readiness-polling release and the discovery-consolidation
candidate produced four measurements per binary. All eight toggles returned
`success: true`, `changed: true`, and `focus_unchanged: true`; independent status
reads confirmed the microphone started and finished unmuted. The candidate's
median was 1.000 seconds (range 0.959–1.098), compared with 1.073 seconds
(range 0.953–1.218) for the baseline in the same session. The observed median
reduction was 73 ms (6.8%). Ranges overlap and there are only four runs per binary,
so this is preliminary timing evidence. Median CLI CPU time fell from 89.4 to
75.9 ms; this excludes Teams' CPU usage. These results measure command completion
and Teams-reported UI state, not audio delivery. Camera and hand actions share
the consolidated backend but were not tested live in this validation.

### Instrumented comparison

A temporary copy of the release at the time used the same buffered, monotonic
timing spans as the initial profile. All six
microphone toggles succeeded with `focus_unchanged: true`; independent status
reads confirmed the microphone started and finished unmuted. The table compares
arithmetic means from six instrumented toggles per version, in milliseconds.
The initial and revised runs occurred at different times, so UI and load
differences remain possible; these are observed timings, not isolated causal
estimates for each change.

| Stage | Initial mean (ms) | Revised mean (ms) |
| --- | ---: | ---: |
| Accessibility setup | 416.5 | 10.2 |
| Accessibility cleanup | 402.6 | 1.0 |
| Full UI reads | 738.0 | 631.0 |
| Verification waits | 306.4 | 306.6 |
| Focus monitoring | 28.0 | 28.5 |
| Button-press dispatch | 0.09 | 0.12 |
| Other, including startup and output | 52.5 | 38.3 |
| **Total** | **1,944.2** | **1,015.7** |

Every revised run performed four full reads instead of five. Both accessibility
readbacks matched on their first poll, with no polling sleeps in these runs.
The initial profile averaged 4,960 visited nodes per command and the revised
profile averaged 4,008; average scan sizes were approximately 992 and 1,002 nodes.
UI reads and verification waits in the revised build accounted for approximately 92% of command
time. "Other" includes trace serialization/output and process startup/exit;
the instrumented revised median was 1.003 seconds (range 0.854–1.140).
The temporary profiling build did not change the normal release executable.

### Accessibility readiness polling

Six release-candidate microphone toggles all returned `success: true`,
`changed: true`, and `focus_unchanged: true`.
Independent status reads before and after confirmed the microphone started and
finished unmuted. Median command time was 1.641 seconds (range 1.598–1.672),
compared with 1.955 seconds (range 1.853–2.059) in six earlier runs of the previous
release. This is an observed reduction of 314 ms (16%); the runs were measured
separately, so changes in Teams' UI and system load are not controlled for.
The measurement includes process startup, output, verification, and cleanup;
it measures Teams-reported state, not audio delivery. Camera, hand, and call-end
actions share the updated accessibility lifecycle but were not tested live in
this validation.

## Main-window exclusion — 2026-10-09

The user confirmed that calls open in separate windows. A read-only audit using
the full traversal found one call surface (116 nodes) and one main shell (813
nodes), with no conflicting call controls and unchanged focus at its endpoints.
The optimization recognizes the main shell again in every microphone/camera
observation, then skips its remaining content. Unknown layouts retain full scans.
The assumption about separate call windows remains a compatibility constraint.

An explicitly authorized comparison alternated out-and-back pairs between frozen
release binaries with full-window discovery and main-window exclusion. It ran 48
toggles: six per control, binary, and diagnostic mode, split evenly between both
directions. All 48 returned success, changed state, and preserved focus. Separate
status reads confirmed that both binaries agreed before testing and that the
microphone finished muted and the camera off, matching the initial states.

The table reports arithmetic mean launch-to-exit time **without `--timings`**,
including startup, verification, cleanup, and output. Each cell has six samples.

| Control | Full scan mean (ms) | Exclusion mean (ms) | Reduction |
| --- | ---: | ---: | ---: |
| Microphone toggle | 673.51 | 318.57 | 52.70% |
| Camera toggle | 876.64 | 458.61 | 47.69% |

Microphone medians were 648.34 → 312.19 ms; camera medians were 890.18 → 457.41 ms.
Separate instrumented means were 707.17 → 404.11 ms for microphone and
810.94 → 466.45 ms for camera. Do not pool instrumented and uninstrumented samples.

The instrumented baseline completed 51 discovery scans; the candidate completed
55. Every candidate scan excluded exactly one main window and completed call
discovery. Mean main-window traversal fell from 819.98 nodes / 107.80 ms to
118 nodes / 17.55 ms. Call-window scans still traversed approximately 117 nodes.
Microphone verification required two observations in every traced run. Camera-on
verification required three in the baseline and four or five in the candidate:
faster reads can start polling before the camera is ready. Both builds retained
two consecutive confirmations and the same polling cadence.

These are small samples from one local session, not a guarantee across UI loads
or Teams versions. They measure Teams-reported state and command completion, not
audio/video delivery. Automated validation passed 500 tests and a release build;
combined source line coverage was 87.93%. No live hand or call-end actions were
part of this comparison.

## Mutation scope expansion — 2026-11-05

The local report-only mutation check expanded from two to five files, adding
`NativeMediaBackend.swift`, `CallEndController.swift`, and `CallStatusSupport.swift`
with the existing five operators and `TeamsCoreTests` target. Discovery produced
156 mutations. The first completed run killed 154, left one survivor, and reported
one compile error.

The survivor changed the native backend's read-budget guard from `remaining > 0`
to `remaining >= 0`, allowing an Accessibility read exactly at the deadline.
A regression test now checks refusal at and after the deadline without another
read or press. The final run identified that test as the killer of the previously
surviving mutation, with activation evidence.

The final run killed all 155 executable mutations, with zero survivors, timeouts,
uncovered mutations, or activation warnings. The remaining compile error was the
existing `while true` conditional-negation mutation in
`AccessibilityExposureReadiness.swift`; it was excluded from the score.
Elapsed runner time was 168.85 seconds on this local run. Reports and the exact
input snapshot are retained under
`.build/mutation-testing/runs/20261105T160312Z-d1x9ri55/`.

All 536 automated tests (487 core and 49 CLI) passed, as did the release build and
diff whitespace checks. No production Swift behavior changed and no live Teams
actions were performed. The mutation result applies only to the configured files
and operators; it does not establish live compatibility or exhaustive fault
detection.

## Shared lifecycle and focus mutation scope — 2026-11-05

The report-only allowlist expanded from five to eight files, adding
`TeamsAccessibilityExposure.swift`, `TeamsMediaCommandSupport.swift`, and
`FocusMonitor.swift`. The operators, test target, timeouts, and single-worker
configuration remained unchanged. The completed run accounted for 210 mutations:
194 killed, one survivor, 13 with no coverage, and two compile errors. There were
no timeouts or activation warnings. The reported score was 93.27%, excluding
compile errors but retaining the survivor and uncovered mutations in its
denominator. Elapsed runner time was 205.77 seconds.

The activated survivor changes `baseline.pid == nil || baseline.window == nil`
to use `&&` in `FocusMonitorState` initialization. It was assessed as equivalent
within the current monitor lifecycle: before initialization finishes, the
window-registration branch independently marks every incomplete baseline as
inconclusive. The state is private, and callers cannot observe it before that
branch runs. Existing tests already exercise complete baselines and each
incomplete combination. The survivor remains visible in the report; no
implementation changes or artificial tests were added to eliminate it.

The 13 uncovered mutations identify native adapter testability gaps: four in
the focused-window AX read and nine in the system accessibility-exposure client
(process selection/generation, Boolean writes, and typed reads). The automated
tests inject fake clients and do not reach these native paths. They remain in
the allowlist and score; addressing them requires separate adapter test seams.

The compile errors are the existing readiness-loop negation and a mutation of
the generic constraint `Focus == FocusMonitor` into invalid `Focus != FocusMonitor`
syntax. Neither is a test failure in the unchanged source.

Reports, per-mutant logs, and the exact input snapshot are retained under
`.build/mutation-testing/runs/20261105T162104Z-oqfeze_r/`. Source/test hashes and
the configuration were checked against this completed run. All 536 automated
tests (487 core and 49 CLI), the release build, and diff whitespace checks passed.
Only mutation configuration and documentation changed. No live Teams actions
were performed, and these results do not establish live platform compatibility.

## Native adapter mutation gaps — 2026-11-05

The accessibility-exposure adapter now accepts process lookup, AX attribute
calls, and virtual time through an injected environment. The focused-window
reader uses the same attribute-call interface. Process selection, generation
checks, native Boolean conversion, error/type checks, and readiness readback
remain in the production adapters and are exercised by fake native results.
Live defaults retain the existing AX calls, polling limits, and timeout reset.

Twelve additional tests cover zero/one/multiple eligible processes, missing
launch identity, terminated or replaced processes, valid and invalid typed
reads, exact Boolean writes, and all readiness outcomes. Integration cases
check a setter error after an applied write, a successful setter without an
applied write, and process replacement during readiness readback. Every case
uses local identity tokens and scripted results; no live Teams access occurs.

The mutation scope and operators are unchanged: 210 mutations across eight
files. All 13 previously uncovered mutations were killed by the new tests with
activation evidence. The completed run reports 207 killed, the same equivalent
focus-initialization survivor, two compile errors, zero uncovered mutations,
zero timeouts, and zero activation warnings. The reported score is 99.52%; the
survivor remains visible and the two invalid mutations are excluded. Elapsed
runner time was 196.71 seconds. Reports and the exact input snapshot are under
`.build/mutation-testing/runs/20261105T164346Z-cpnsu2xf/`; source/test hashes and
the configuration were checked against the completed run.

All 548 automated tests (499 core and 49 CLI), the release build, and diff
whitespace checks passed. Combined production source line coverage was 89.83%
(2,801 of 3,118 lines), including the unexercised live forwarding files. Detailed
coverage output is retained in `.build/native-adapter-coverage.json`. The tests
validate adapter decisions, not the live AppKit/Accessibility forwarding layer
or Teams compatibility. The suite remains report-only, and the equivalent
survivor's production logic was left unchanged.
