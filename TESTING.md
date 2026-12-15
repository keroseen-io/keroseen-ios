# Testing keroseen for iOS

Three kinds of tests, and a coverage floor in CI over all three.

| | Where | Runs | What it's for |
|---|---|---|---|
| Unit | `Tests/KeroseenTests`, `Tests/KeroseenDiagnosticsTests` | `xcodebuild test -scheme Keroseen-Package` | Pure logic: the wire format (a native app's report byte for byte, in `WireEncodingTests`), the queue against a mock `URLProtocol`, config rules, masking with `layer.render`, shake detection, the log buffer, the reporter's on-device id (`IdentityTests`: made once, kept in the SDK's folder, never replaced because it can't be read), the bindings' hooks (`BindingTests`) and network calls (`BindingNetworkTests`: each beside the same call through `URLSession`'s helper, calls before the settings are known, a long error scrubbed within a bound, threads), what core keeps for KeroseenDiagnostics (`DiagnosticsSeamTests`); and KeroseenDiagnostics (below) |
| App-hosted | `Example/KeroseenHostedTests` | the `KeroseenExample` scheme (also runs the unit tests) | Real windows in a real scene: pixel tests of masking and recording, and the SDK driven as a reporter drives it (below) |
| UI | `Example/KeroseenUITests` | `scripts/e2e.sh` | The example app against `scripts/mock-api.py`: the whole report flow to the mock, the sheet's check-and-send and "what's sent" pages, the floating button's styles and keroseen's own button, and a handled error through KeroseenDiagnostics |

```sh
SIM='platform=iOS Simulator,name=iPhone 17'
xcodebuild test -scheme Keroseen-Package -destination "$SIM"
xcodebuild test -project Example/KeroseenExample.xcodeproj -scheme KeroseenExample -destination "$SIM"
DESTINATION="$SIM" scripts/e2e.sh
```

## KeroseenDiagnostics

The crash reports and handled errors library (README › Crash reports and handled
errors) is a product of its own, with its own tests:

- **Unit** (`Tests/KeroseenDiagnosticsTests`): `WireTests`, the wire format byte for
  byte against golden copies in `Fixtures/` (a full and a minimal handled error, a crash,
  a hang, and a post), only the contract's keys, the answers table, backoff, scrubbing (a
  long text within a bound too) and cutting;
  `ReductionTests`, MetricKit's payloads reduced to items: step 0's four real crashes
  (`Fixtures/metrickit/probe-*.json`, from an iPhone on iOS 26.6.2, as
  `jsonRepresentation()` gave them), held to keroseen's API's own reduction of the same
  reports (`api-probe-crashes.json`, a copy of its
  `packages/api/src/__tests__/fixtures/diagnostics/probe-crashes.json`); an Objective-C
  exception's crash and an aggregated hang as MetricKit's own `jsonRepresentation()` writes
  them (`framework-shapes.json`: written once by the iOS 26.3 Simulator's MetricKit from
  objects made with its initializers, so its real keys and shapes, `objectiveCexceptionReason`
  included, with made-up frames; the throwaway code isn't kept); a hang in Apple's documented
  shape (`hang-documented.json`: no device has delivered one yet); and payloads made in the
  test for each rule: the heaviest path and its samples, a hang's order (a root-first path
  turned round, `callStackPerThread` when the ends don't say) and a crash's (never turned),
  the attributed and main threads first, the caps, frames without a UUID or an exact offset
  and address, a thread the API would read as root first, a report without its attributed
  thread, the exception's fields, ranges and scrubbing, the composed message, the report's own
  build and channel, the time (and one that isn't a number), the client id, only the reports
  the library accepts, a stack too deep for JSON (and two such crashes in one minute with no pid,
  told apart by their threads), and payloads that aren't one. The tests
  read the fixtures' JSON into the dictionary `dictionaryRepresentation()` gives (the same
  graph, checked on that Simulator); `MetricKitSourceTests`, MetricKit's own subscriber as
  far as a Simulator takes it (subscribing, the past payloads, stopping), and the Objective-C
  shim (`KeroseenDiagnosticsShim`, which sends MetricKit's serializer to the payload, and reads
  its past payloads, inside `@try`) catching real `NSException`s from a stand-in payload, one
  raised inside Foundation and one by name;
  `StackTests`, each frame's binary UUID and offset read independently from dyld, the
  caps, and the app's own binaries; `DiagnosticsTests`, `record()` against a fake core
  and API (what's captured, the caller as the first frame, never `userInfo`), its limits
  (20 a launch, a repeat within a minute, 50 files, 7 days), the project's switches (off
  and paused delete what was queued, a refused key keeps it), the app's consent, errors
  from before core is ready, records from other threads reaching the main thread only when
  kept, consent required by a second `start` before core is ready, the app's
  answer and the marks for MetricKit's reports when they can't be read (nothing
  collected, sent or marked again until they can, the app's "no" still deleting,
  and ending "collecting since" once, when they're read; marks JSON can't hold aren't written
  back), both written with no protection
  class (a scan of the source: a Simulator has none),
  each answer (202, 400, 401, 404, 413, 429, 5xx, offline),
  batches of 10 and 256 KB, Wi-Fi only, a post cancelled mid-flight, and MetricKit through
  a fake source (started and stopped by the switches, consent, a refused key and iOS 16.1; a
  probe crash to the API; nothing from before the app or the project allowed collecting, across
  launches, each kind from its own start; in the minute collecting began, only a report from a
  launch that was collecting, by its pid, with MetricKit's minute-floored times; a payload from
  before collecting not even read; each report once however often it's handed over, and seen
  only once it's on disk; the last 8 launches' pids; a kind that's off; a payload handed over as the source stops; one
  that can't be read; the composed message only where the project takes it; the seen list's
  limits; a crash's 413; a payload MetricKit can't serialize, a real `NSException` caught by
  the shim, dropped while the rest go on; in the minute collecting began, a hang refused even
  with this launch's own pid; the reading marker in the marks, which holds the time of the
  payload being read in whole seconds, rounded up, and spans only the serializer and the
  reduction, left over, so past payloads from then or before aren't read while newer past
  payloads, and deliveries of any time, are); `PublicAPITests`.
  They wait on what they check, never for a fixed time: `drain` waits for the
  library's queue, `answered` for its answers to posts (`answers`), and a check
  that nothing more is sent first waits for the state that makes it so (a
  switch off, a refusal, the next send's timer, `nextSend`). A post's timer and
  URL loading's start of a request run off that queue, and a loaded CI runner
  delays them: a fixed wait there made two tests fail in CI.
  And each test stands alone: it has its own fake API (`FakeAPI`), which only
  the sessions of the libraries it made reach, and it ends once their posts in
  flight are answered (`inFlight`); anything of theirs later reaches its closed
  API, which keeps nothing. With one fake for all, a post an earlier test left
  in flight, which URL loading started seconds late, was the first post
  another test saw, and failed it in CI. `KEROSEEN_FAKE_API_LATENCY=0.3`
  (`TEST_RUNNER_KEROSEEN_FAKE_API_LATENCY` with xcodebuild) starts every
  request that late, as a loaded runner can: the tests pass with it, and with
  one fake for all, three of them failed every time.
- **App-hosted** (`DiagnosticsEngineTests`): the library against a real engine and
  `HostedAPI`, through the live seam: what core hands over (identity, switches, refused
  against paused, from the cache at the next launch), the named screen never a view
  controller's title, a handled error end to end with the engine's own headers, an error
  recorded before the engine is ready, the library's `401` sending core quiet, the
  project turning handled errors off or pausing, crash reports on starting MetricKit's own
  subscriber in a real app and a pause removing it, the marks read again when the app comes
  to the foreground or the network returns after a launch that couldn't read them, and core with the library not
  started sending and keeping exactly what it did (the app that doesn't link the library at all is
  `footprint.sh`'s `WithKeroseen`, checked with `otool`, and `WireEncodingTests`).
- **UI** (`DiagnosticsUITests`, in `scripts/e2e.sh`): Help › Record a handled error in
  the example app to `scripts/mock-api.py`, which checks each item as the API's schema
  does; the script then checks the item it took.
- **Against the API's own schema:** `scripts/check-diagnostics-contract.sh` parses the
  golden copies, the crash and the hang included (and, from `scripts/e2e.sh` with
  `KEROSEEN_REPO` set, the item the mock took), with keroseen's zod `AppDiagnosticItem` and
  `AppDiagnosticsInput`. It needs a keroseen checkout, so CI doesn't run it. The API's
  exported JSON Schema (`packages/api/schema/app-sdk.schema.json`) has had the route since
  7 November; copying it in for CI, as the Android repo does, is still to do.

## The app-hosted tests

They run inside the example app, so they have a `UIWindowScene`, real
`drawHierarchy`, real presentation and real timers.

- **`BindingEngineTests`**: the SDK as keroseen's React Native and Flutter
  bindings drive it (Sources/Keroseen/Public/Bindings.swift): the binding in
  `X-Keroseen-SDK` and `app_context.framework`, none to an API that doesn't
  take it and none from a native app; the screens a binding names; and the
  capture hook: its screenshot with its listed masks painted, one capture for
  two triggers, no recording while it's registered (even one registered
  after the sheet opened), an all-grey screenshot when it fails, answers
  nothing or something unusable, or runs out of time, a late answer
  dropped, and a silent report's screenshot; and the binding's network
  calls (`recordNetworkCall`) from before the project's settings are known:
  kept through its answer and sent in a report; dropped, with the helper's
  from an instrumented session, when a paused project answers; dropped
  when the key is refused at the first ask; kept at once from saved
  settings that are on, dropped from saved ones that are off or refused;
  and kept through an offline first launch until an answer that says the
  project is switched off (`HostedAPI.holdConfig()` holds the answer,
  from a queue of its own, and `DiagnosticsSeam.hook` counts the engine's
  settings applied). The network log is the process's, so these start and
  end with it empty. Its last tests start `Engine.shared` through the
  bindings' `start`, and take it out again, once it has asked for its
  settings (from `127.0.0.1:9`, which refuses; its settings applied are
  counted through `DiagnosticsSeam.hook`), so its answer can't change the
  network log in the next test.
- **`DiagnosticsEngineTests`**: KeroseenDiagnostics against a real engine (above).
- **`EngineTests`**: an engine started on its own folder against `HostedAPI`,
  a mock of keroseen's API inside the test process (`HostedSupport.swift`):
  fetching, caching and refreshing the settings (when the app comes back, when
  the network returns, at most once a minute), quiet mode after a `401` (asked
  about again at the next launch, not within the hour in one run; a paused or
  switched-off project not until the hour is up), the
  screenshot trigger, the first-run tip, silent reports' attachments, the
  reporter's on-device id (made at the first report, the same in every report,
  another after the folder goes), a queued report that can't be read at launch
  (kept, and sent once the app comes to the foreground), and the upload limit.
- **`PresenterTests`**: the report sheet in its window, through the actions its
  buttons call: sending and each answer's banner, offline, a report that can't
  be saved, cancelling and discarding, the recording round trip back into the
  sheet, markup, voice notes, and which draft media is deleted when.
- **`OverlayTests`**: the floating button coming and going, banners, the tip,
  the recording bar, the mask preview, and which touches the overlay takes.
- **`FloatingButtonTests`**: the button's styles (their shapes and 44-point
  targets), where each sits against real bars (a `UITabBarController`'s,
  SwiftUI's `TabView` and bottom toolbar, a navigation controller's toolbar,
  a bar in the safe area, the app's insets), where a drag leaves it and that
  it's remembered, fading while content moves (and snapping under Reduce
  Motion), Reduce Transparency, colour, VoiceOver and the Large Content
  Viewer, that no style is ever in a screenshot, and `KeroseenReportButton`
  and `.keroseenReport()` in an app's bar: masked, and opening the reporter.
  Also: bars that appear without a touch, another SDK's key window, a
  presented screen's toolbar, bars that don't reach the bottom or span the
  screen, the edge tab away from the screen's edge, the keyboard, insets that
  would push it off screen, every scroll view around a touch, no fading under
  Reduce Transparency or Increase Contrast, the reporter waiting for a menu
  (a real UIKit menu and a stand-in for one that never closes), taps on
  keroseen's own button left out of the trail, the tap observer driven
  with stand-in touches, and Settings › Branding's icon on the compact and
  edge buttons (each preset tinted, the logo in the icon colour and drawn
  again when it changes, an uploaded icon, the bug before the settings
  arrive, and a change while the app runs).
- **`MarkupEditorTests`**: each tool, the colour menu, text, ink, Undo and Done,
  in the screenshot's own points.
- **`MicrophoneVoiceNoteTests`**: the microphone permission's outcomes, which
  finished recordings are kept, and that the app's audio session is given back.
- **`PixelTests`**, **`HostAppTests`**, and **`StartCostTests`**, which starts
  `Engine.shared` and so has to run last. Test classes run in alphabetical
  order, so a new class must sort before it.

Each engine a test starts has its own project key and folder, so one test's
requests and files never count in another's. Only `PublicAPITests`,
`BindingEngineTests` and `DiagnosticsEngineTests` put one in `Engine.shared`, and
they take it out again.

## The UI tests

`scripts/e2e.sh` starts `scripts/mock-api.py`, runs `ReportFlowUITests` (a
report from the floating button to the mock, with markup, a recording and a
network call, which the script then checks part by part) and `SheetUITests`
(what the check-and-send and "what's sent" pages offer and say is sent: each
switch, the note-or-voice rule, a network call's redacted body, the reporter,
markup that's been undone), `SheetLayoutUITests` (the sheet at the largest
text size) and `ButtonStylesUITests` (each floating button style above the
example's tab bar or its own bar, at the largest text size too, and
keroseen's own button in its navigation bar, each opening the reporter and
cancelling, so the mock still gets one report). With `DESTINATION=id=<simulator>` it also turns the
example app's microphone off for the test of that state, and resets it to
"ask" afterwards. It fails if any UI test fails.

### What the SDK lets tests reach

A few things are open to the tests without changing what the SDK does:

- `Engine.start(root:session:)`: the SDK's folder and the URL session's
  configuration. The SDK calls `start()` with the defaults (Application Support,
  an ephemeral session).
- `Engine.lastConfigFetch` and `lastConfigAttempt` aren't private, so a test can
  make the settings an hour old without waiting an hour; `networkChanged(_:)`
  isn't private, so a test can take the network away and bring it back.
- `VoiceNoteRecorder.start(permission:ask:)`: the permission and the prompt,
  which default to the system's.
- `OverlayController.reduceMotion`, `OverlayController.stillDelay` and
  `FloatingButtonView.reduceTransparency`: Reduce Motion, how long content is
  still before the floating button comes back (a second), and Reduce
  Transparency, which default to the system's.

UIKit has no public way to tap an alert's button, so `UIAlertController.tapAction`
in `HostedSupport.swift` runs the action's handler. The pan and tap recognizers
the tests send to the markup editor and the floating button are scripted
subclasses (`ScriptedPan`, `ScriptedTap`).

### What isn't tested here

- MetricKit's delivery. The Simulator gets no payloads, and an `MXDiagnosticPayload`
  can't be made in a test without MetricKit's private initializers, so the few lines that
  read one (`MetricKitSource.didReceive`) don't run here; the payloads' contents do, through
  a fake source. A real crash and hang on a
  device, a hang tree's real shape, where an Objective-C exception's reason sits in the
  JSON, delivery beside another MetricKit subscriber, and launch time with the subscriber
  are the device checks in RELEASING.md › MetricKit on a device.

- `KeroseenReportButton`'s mask in a bar relies on how SwiftUI draws a styled
  button there, and has been checked only on iOS 26.3, the one runtime this
  Mac has: check it on an older runtime before a release (RELEASING.md). Its
  VoiceOver hint and its Large Content Viewer
  (`.accessibilityShowsLargeContentViewer()`) can't be checked by a test: SwiftUI provides both through its
  accessibility tree, which it doesn't build in an app-hosted test, and
  XCUITest exposes neither. Check them with VoiceOver and a long press on a
  device before a release.
- A menu is recognised by UIKit's private class names (`_UIContextMenuView`
  in a container on the window); if they change, the reporter opens at once,
  as before, and the menu can be in the screenshot.

- Recording a voice note from the microphone: a test can't speak, CI has no
  microphone, and the first recording asks for permission. Recordings are handed
  over as `AVAudioRecorder`'s delegate hands them instead.
  `scripts/e2e-staging.sh` records a real one.
- Data protection before the first unlock: a Simulator has none. The tests take
  away the permission to read a file instead (the on-device id, a queued
  report's record, the app's answer about crash reports, the library's marks for
  MetricKit's reports), so they hold what the
  SDK does with one that's there and can't be read. The rest is in RELEASING.md
  › Before the first unlock.
- Network changes as `NWPathMonitor` reports them, and shaking (the Simulator has
  no accelerometer). The rules behind both are unit-tested; the device checks
  are in RELEASING.md.
- A live camera: the Simulator has none, so the pixel tests' camera preview has
  no session and shows only its background. They play a real video (a clip the
  test makes), which the Simulator's `drawHierarchy` does draw. Whether a device
  draws a camera's or a video's frames is a device check in RELEASING.md: the
  test that a video shows holds its frames to what the Simulator's own drawing
  of the window has, and its layer's bars to showing anywhere.

## Coverage

CI fails when less of the SDK's code is covered than the floor in
`.github/workflows/ci.yml`. It counts the lines in `Sources/Keroseen/` and
`Sources/KeroseenDiagnostics/` (and its Objective-C shim's, `Sources/KeroseenDiagnosticsShim/`, where a
run reports them: the example scheme's runs don't list that file today; `MetricKitSourceTests` runs it) that ran in the example scheme's run (unit and
app-hosted tests) or in `scripts/e2e.sh`'s (UI tests), merged line by line, so a
line counts once whichever tests ran it. It prints each module's own figure too.

```sh
SIM='platform=iOS Simulator,name=iPhone 17'
xcodebuild test -project Example/KeroseenExample.xcodeproj -scheme KeroseenExample -destination "$SIM" \
  -enableCodeCoverage YES -resultBundlePath /tmp/hosted.xcresult
DESTINATION="$SIM" RESULT_BUNDLE=/tmp/ui.xcresult scripts/e2e.sh
scripts/coverage.py /tmp/hosted.xcresult /tmp/ui.xcresult           # per file
scripts/coverage.py --min 94.8 /tmp/hosted.xcresult /tmp/ui.xcresult  # as CI checks it
```

- The figure is distinct lines. Xcode's coverage report counts a line once for
  each function or closure it's in, so its percentages for the same run differ
  (and `xccov merge` of two runs gives figures lower than either run's).
- The UI scheme lists the package's test targets, skipped, only so that
  coverage includes the package's files (`Example/project.yml`).
- The floor is 94.8%; the figure was 94.92% when it was set on main (Xcode
  26.3, 5,105 of 5,378 lines: core 94.47%, 4,599 of 4,868, and
  KeroseenDiagnostics 99.22%, 506 of 510). Before the library it was 94.3%,
  at 94.38% with the bindings' hooks. With the floating button merged it
  measured 95.91% (5,624 of 5,864 lines: core 95.58%, 5,108 of 5,344, and
  KeroseenDiagnostics 99.23%, 516 of 520).
- Why it varies: some lines run only when timing lets them. The UI run
  moves by a point or so on its own (an animation finishing before or after
  a check, a retry a test may or may not hit), and the app-hosted run by a
  few lines (a timer that does or doesn't fire before a test ends, a
  notification the system may post). Merged, that's about a quarter of a
  point: the floating button's branch measured 94.98% (twice) to 95.45% on
  clean runs. Keep the floor half a point or so under the lowest figure two
  clean runs give, not at one run's figure.
- When you add code, add its tests in the same change. When coverage goes up,
  raise the floor to just under the new figure.
