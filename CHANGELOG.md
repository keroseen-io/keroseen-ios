# Changelog

All notable changes to keroseen for iOS. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-10

Release 1, the first release: the `Keroseen` library (shake to report) and the
opt-in `KeroseenDiagnostics` library (crash and hang reports from MetricKit,
and handled errors). Tagged `0.1.0`, with no `v`, so Swift Package Manager
reads it as the version.

### Added

- The check step says a voice note is "Turned into text by AI after it's
  sent" only where keroseen's service transcribes the project's voice notes:
  when the settings' `voice_transcription` is `true`. keroseen's production doesn't send voice
  notes to its speech model yet, so there the voice note's row says nothing
  under its title. A missing field (an API from before it), or anything but
  `true`, reads as off, and so does the cache written before it. The README's
  "What's sent" and PRIVACY-LABELS.md say the transcript is made only where
  keroseen's service transcribes voice notes, and that the check step says so
  when it does. `scripts/mock-api.py` sends it (false
  unless `--voice-transcription`, and not at all with `--no-accepts`).

- The `Keroseen` Swift package: one library, no dependencies, iOS 15 and
  later, with a privacy manifest.
- `Keroseen.start(projectKey:options:)`, with typed options. It does
  nothing heavy on the main thread.
- Ways to report: shake (through the accelerometer, with no hooks), an
  optional floating button, `Keroseen.showReporter()`, a silent
  `Keroseen.report(...)`, and a screenshot trigger in debug and TestFlight
  builds only.
- A masked screenshot. Secure, one-time-code, password and card fields are
  always masked; other text inputs and web views by default; views marked
  private (`keroseenPrivate` in UIKit, `.keroseenPrivate()` and
  `KeroseenPrivate { }` in SwiftUI) always. Masking fails closed. A view an
  app places by its layer alone (`addSublayer(view.layer)` with no
  `addSubview`), straight on a view's layer or under a layer that isn't a
  view's, is found through the layers and checked too, whether or not
  UIKit's `subviews` lists it (a cache that `addSublayer` doesn't update).
- Camera previews, video and Metal views are masked whole, by default, in
  screenshots and every frame of a recording (a video player's
  `AVPlayerLayer` only with `privacy.maskVideo` since: Changed, below): a view whose layer, or a layer
  under it, is an `AVCaptureVideoPreviewLayer`, `AVPlayerLayer`,
  `AVSampleBufferDisplayLayer`, `CAMetalLayer` or `CAEAGLLayer`, or an
  `MTKView`, and any of those layers added straight to the window's layer
  (video players, camera screens, games, SceneKit, SpriteKit, ARKit and
  RealityKit views, and maps). The Simulator's `drawHierarchy` draws a
  playing video's frames, and what a device's draws isn't documented, so
  they fail closed. `keroseenShowContent` on a UIKit view shows that view's
  (a game's), never what's private, a secure, password, one-time-code or
  card field, or a masked text input or web view; SwiftUI's `Map` and
  `VideoPlayer` don't give you their view, so a SwiftUI app sets it on an
  `MKMapView`, or an `AVPlayerViewController`'s view, in a representable.
  `privacy.maskMedia: false` turns it off for the whole app, which also
  shows every camera preview and video in it. A layer whose delegate is some
  other view is still looked at, and the scan ends even when UIKit lists a
  view among its own subviews (it can once a sublayer's delegate is that
  view); a masked view masks only what's inside it, not an ancestor UIKit
  lists that way. About 3 KB of download (Xcode 26.3: 444.9 → 448.0 KB
  added; about 438 of 440 KB in CI, FOOTPRINT.md), in the binary's same
  16 KB page; budgets unchanged.
- The report sheet, markup (pen, marker, arrow, box, text, hide), voice
  notes, the masked in-app screen recorder, and the check-and-send step,
  in their own window, with VoiceOver labels, Dynamic Type and a localisable
  strings table.
- Context: device and app fields, the screen trail (`.keroseenScreen(_:)`,
  `Keroseen.trackScreen(_:)`, and the top UIKit view controller), taps, a
  log buffer that survives relaunch (`Keroseen.log`), network metadata
  through `Keroseen.instrument(_:)`, and `Keroseen.identify(email:name:)`.
- An offline queue on disk, bounded by count, size and age, with one
  `Idempotency-Key` per report, backoff with jitter, a Wi-Fi-only option,
  and lifecycle events (`Keroseen.onReportEvent`).
- Remote settings from `GET /api/app/config`, cached for an hour, with safe
  defaults, and quiet mode for a refused key or bundle ID or a paused
  project.
- `Keroseen.showMaskPreview()`, to check what's masked while you build.
- Open, dismiss and submit callbacks.

- A rolling device profile: free memory and heat every five seconds, kept in
  memory for a minute, sent with a report the reporter leaves "Device and app"
  on for. Off with `features.deviceProfile: false`.
- Optional fields newer than the API: the API refuses keys it doesn't know, so
  `device_profile` is read and sent only when `GET /api/app/config` lists it
  in `accepts` (cached with the config). A config without `accepts`, from an
  older API, gets none of the newer fields, so its reports aren't refused.
  `scripts/mock-api.py --no-accepts` (and `OLDER_API=1 scripts/e2e.sh`) plays
  that older API.
- Hooks for keroseen's React Native and Flutter bindings (phase 1 of
  docs/mobile-frameworks.md in the keroseen repo), as SPI an app can't see
  (`@_spi(KeroseenBindings)`, Sources/Keroseen/Public/Bindings.swift; "For
  binding authors" in the README). A native app's reports and headers are
  byte for byte what they were (a test holds them to main's).
  - Who the binding is: `Keroseen.start(projectKey:options:framework:
    frameworkVersion:bindingVersion:)` adds it to `X-Keroseen-SDK`
    (`ios/0.1.0 react-native/1.0.0`) and sends `app_context.framework`
    (`{ name, version }`, `react_native` or `flutter`) when the config's
    `accepts` lists `framework`. Check and send shows it.
  - Screen names: in an app a binding started, screens are only those it
    names with `trackScreen` (React Navigation's route, Flutter's), never a
    view controller, so before it names one a report is about "Unnamed
    screen".
  - A capture hook (`Keroseen.setCaptureHook(_:)`), for a framework that
    draws its own canvas: the SDK calls it for each screenshot instead of
    drawing the window, waits half a second for it at most, and paints the
    masks it lists over its image again. If it fails, answers nothing or
    something the SDK can't use, or runs out of time, the screenshot is all
    grey: never the window drawn without its masks. No screen recording
    while one is registered.
  - Network calls a framework makes outside `URLSession` (React Native's
    `fetch` and `XMLHttpRequest`), recorded with
    `Keroseen.recordNetworkCall(method:url:status:durationMs:startedAt:error:
    requestBody:responseBody:)`, from any thread, as keroseen-android's
    `recordNetworkCall` (milliseconds, as every binding times calls). It
    keeps what `instrument(_:)`'s helper keeps, with the same redaction:
    http and https addresses only (checked before anything's parsed),
    trimmed, without query string, fragment, user name, password or `;`
    path parameters; bodies only while the project and the app allow them,
    text only, sensitive keys replaced, none over the cap or cut short; no
    status for a failed call. An error's text is cut to 4,000 characters
    (without a word cut through), then kept on one line without query
    strings, user names and passwords or email addresses. Calls made before
    the project's settings are known (before `start`, while the first
    settings are fetched with none saved, or while a first launch can't
    reach the API) are kept without bodies, the most recent
    `network.maxCalls` (50 before `start`), and dropped if the first answer
    says keroseen is off for the project (paused, switched off, or its key
    refused). A start time more than a day before or after now is taken as
    now, with a debug message: Foundation's ISO formatting traps on a date
    far enough off. Where it differs from keroseen-android's (calls before
    the settings, a status of 0, a failed call's status): README › For
    binding authors. The React Native binding can use it in place of its
    shim into the internal network log (`ios/Swift/NetworkCalls.swift` in
    keroseen-react-native), which loses calls made before the settings
    arrive. Tests: `BindingNetworkTests` (each call side by side with the
    helper's, calls before the settings are known, the bound, a long error,
    threads; under Thread Sanitizer too) and seven in `BindingEngineTests`
    against a real engine (nothing saved, a paused project with the
    helper's calls too, a key refused at the first ask, saved settings on,
    saved settings off or refused, and an offline first launch followed by
    a switched-off answer). Footprint, with Xcode 26.3: 1.4 KB of download
    and 392 bytes of binary, in its same 16 KB pages (about 459 of 460 KB of
    download in CI; FOOTPRINT.md). No budget changed.
  - `scripts/mock-api.py` takes `framework` as the API does; `scripts/e2e.sh`
    checks the example app sends no binding and no framework.
- `KeroseenDiagnostics`, a second library product for the project's Errors
  tab (build step 6 of docs/crash-reports.md in the keroseen repo; not
  released: the Errors tab for iOS apps is on staging only). An app that
  doesn't add it links, collects and declares nothing of it, and sends
  exactly what it did (an app-hosted test holds core alone to that).
  - `KeroseenDiagnostics.start(requireConsent:)` (no default: Changed, below),
    in either order with `Keroseen.start`, and `setCollectionAllowed(_:)`, the
    app's own switch, remembered across launches.
  - `KeroseenDiagnostics.record(_:context:)` for handled errors: the domain
    and code, the `localizedDescription` and `context` with emails, tokens,
    keys and addresses' queries taken out, the screen the app named (never a
    view controller's title), and the call stack as binary UUIDs and
    offsets, the caller first. Never `userInfo`. 20 a launch; the same error
    from the same place within a minute isn't kept again. From any thread.
  - The project's switches (`GET /api/app/config`'s `diagnostics`): nothing
    unless the project turns crash reports on; a kind turned off, or a pause,
    deletes what was queued and sends nothing; a refused key keeps it (7
    days) and sends nothing, and the library's own `401` sends core quiet.
  - `POST /api/app/diagnostics`, the API's `AppDiagnosticItem` exactly:
    queued on disk (50, 7 days), up to 10 a post within about two seconds,
    and each answer as the API's table says (202, 400, 401, 413, 429, 5xx).
    Wi-Fi only with `queue.wifiOnly`.
  - Crash and hang reports from MetricKit (below).
  - Its own privacy manifest: no required-reason API, and Other Diagnostic
    Data, linked. `scripts/check-privacy-manifest.py` checks both manifests.
  - Tests: unit (`KeroseenDiagnosticsTests`, the wire format byte for byte
    against golden copies), app-hosted (`DiagnosticsEngineTests`, with a
    real engine), and a UI test of one handled error to the mock, which now
    takes `POST /api/app/diagnostics` as the API does.
    `scripts/check-diagnostics-contract.sh` parses the golden copies with
    the API's own zod schema (it needs a keroseen checkout).
  - Footprint: 68.4 KB of binary and 37.1 KB of download over core (Xcode
    26.3), against its own budget of 110 and 40 KB, the plan's.
- Crash and hang reports in `KeroseenDiagnostics`, from Apple's MetricKit
  (build step 7 of docs/crash-reports.md in the keroseen repo; not released).
  Nothing for an app to call beyond `KeroseenDiagnostics.start(requireConsent:)`,
  and no crash or signal handler.
  - A MetricKit subscriber while the project has crashes or hangs on and the
    app allows collecting, on iOS 16.1 or later only (on 16.0 a second
    subscriber can crash the app). It reads the payloads MetricKit handed over
    before it subscribed too, and reads a payload's contents
    (`dictionaryRepresentation()`) only if its times say it can hold a report
    from while it was collecting.
  - Each crash or hang becomes the API's `AppDiagnosticItem`: up to 8 threads
    (the attributed one, then the main thread), 128 frames each, as binary UUIDs
    and MetricKit's own offsets; a hang's most sampled path with its samples and
    its duration; a crash's exception type, code and signal, termination reason
    and memory region, and an Objective-C exception's name, class and format
    (MetricKit's `objectiveCexceptionReason`), scrubbed (its composed message
    only where the project takes it, never its arguments); the build and device
    the report names; the minute it began. Never the pid, region format or
    signposts. A crash's stack is sent innermost first as MetricKit gives it; a
    hang's is turned round when it comes root first. A report whose attributed
    thread can't be sent isn't sent.
  - Sent only from while it was collecting, each kind from when it was turned
    on: a crash from before the project turned crash reports on, while they
    were off or paused, or while the app's users said no, is never sent, even
    when MetricKit hands it over later. A report's time is the minute it began,
    so in the minute collecting began one is sent only if its pid (iOS 17 and
    later) is one of the launches that were collecting, kept on the device
    (the last 8) and never sent. Each report goes once (an id made from the
    report itself, and a list of those written to disk), however often
    MetricKit hands it over.
  - A stack too deep for JSON (about 250 frames, a stack overflow's: MetricKit's
    JSON comes out empty, and JSONSerialization can't read it back) is read
    from the dictionary.
  - MetricKit's serializer is called through a small internal Objective-C
    target, `KeroseenDiagnosticsShim` (not a product), inside `@try`: on the
    Simulator it raised an Objective-C exception for made-up call stacks over
    about 130 frames deep, which Swift can't catch. Such a payload is dropped,
    debug-logged by the exception's name, and tried again if it comes again.
    Past payloads are read oldest first, and a marker on disk holds the time of
    the one being read (in whole seconds, rounded up) while MetricKit's
    serializer and the reduction run. If the app ends there, later launches
    skip past payloads from then or before; newer past payloads, and every
    payload MetricKit delivers as it comes, still go.
  - In the minute collecting began, only a crash is vouched for by its launch's
    pid; a hang needs a time at or after collecting began.
  - The client id hashes the threads as they're sent, so two deep crashes in
    one minute with no pid (iOS 16) are two items.
  - Its privacy manifest declares Crash Data and Performance Data, not linked.
  - The example app's Help menu can crash it (also 300 calls deep), hang it and
    switch crash reports off for the device, for the device checks (RELEASING.md
    › MetricKit on a device); `LaunchTimeUITests` can point the app at a real
    project, to time launches with the subscriber on a device.
  - Tests: step 0's four real crashes (iOS 26.6.2) as fixtures, held to the same
    threads, binaries and exceptions keroseen's API reduced them to (its fixture,
    copied in); an Objective-C exception's crash and an aggregated hang as
    MetricKit's own `jsonRepresentation()` writes them (on the Simulator, from
    made-up objects); a hang in Apple's documented shape; golden crash and hang
    items, which parse with the API's zod schema
    (`scripts/check-diagnostics-contract.sh`; checked once by hand against its
    exported JSON Schema, which CI doesn't do yet: TESTING.md); each rule and
    malformed payload; the library's handling through a fake source.
  - Footprint, over core with Xcode 26.3: 103.7 KB of binary (from 68.4) and
    56.3 KB of download (from 36.4), inside its 57 KB download budget with the
    guard against MetricKit's serializer (Changed, below; raised from 55 KB,
    approved on 1 Dec 2026). It links MetricKit, which an app with core alone doesn't.
    With the bindings' network calls in core too, CI reads 103.5 KB of
    binary and 56.4 KB of download (Xcode 26.3 reads 119.6 KB, a 16 KB page
    more: FOOTPRINT.md).
- `scripts/check-privacy-manifest.py`, in CI, holds the privacy manifest to the
  code. `FOOTPRINT.md`, `PRIVACY-LABELS.md` and `RELEASING.md`.
- CI now fails if `Keroseen.start()` adds more than 300 ms to launch.
- Network request and response bodies (redacted, at most 4,096 characters
  each), only when the project turns `network_bodies` on.
- A screenshot the reporter switches off isn't sent at all.
- The floating button takes its colour, size and icon from Settings ›
  Branding, as the website widget does: the bug, pin, chat, star or keroseen
  logo, or the org's uploaded icon, which arrives as a PNG (`button` in
  `GET /api/app/config`). Its icon is white, or near-black on a light colour,
  by the widget's 3:1 rule; so are the keroseen logo's keyline and base block,
  which on a pale colour the widget draws white and loses. A small button is
  44 points, iOS's smallest touch target. An API without `button` gets the
  widget's defaults. An uploaded icon that can't be opened shows the org's
  preset (`preset_icon`), or the bug from an API that doesn't send one.
- The floating button's styles, chosen with `triggers.floatingButton`:
  `.compact` (the default), a 40-point Liquid Glass button (the thick system
  material before iOS 26) with a 44-point target and the icon chosen in
  Settings › Branding in the app's `accentColor`, else its window's
  `tintColor`; `.edge`, a 26 × 52 tab
  flush with the side of the screen (a 44 × 64 target), dragged along it or
  to the other side, and a rounded tab where the safe area stops short of the
  edge (landscape with a notch or Dynamic Island); `.branded`, Settings ›
  Branding's look, which the button had before, dimmed while pressed; and
  `.off`. The icon is black or white where the accent wouldn't reach 3:1
  against the button's usual colours (a navy accent in dark mode). Reduce
  Transparency gives a solid fill; the button follows the app's light or dark
  mode, including one the app sets for itself.
- Compact and edge show the icon chosen in Settings › Branding, in the app's
  colours: a preset (bug, pin, chat, star) or the uploaded icon's shape as a
  template the icon colour tints, or the keroseen mark with its keyline and
  base block in that colour; about 20 points on the compact button and 16 in
  the edge tab, and drawn again at 48 points for the Large Content Viewer.
  An uploaded icon that won't open, or whose damaged file draws nothing, is
  the org's preset (`.branded` too), and before the project's settings
  arrive it's the bug. It follows a change in
  Settings › Branding while the app runs. The glass, size and placement don't
  change; only `.branded` takes Branding's colour and size.
- The floating button sits on the trailing side, 12 points above the app's
  tab bar or toolbar, or 16 above the safe area: UIKit's and SwiftUI's tab
  bars and toolbars (from iOS 26 a toolbar isn't a `UIToolbar` in the window,
  so the innermost screen's safe area says where it is, a presented screen's
  included), a bar the app adds with `additionalSafeAreaInsets`, and any other
  `UITabBar` or `UIToolbar` along the bottom and across most of the screen.
  It looks again half a second after each touch (a pushed screen can hide the
  tab bar), about once a second while it shows (a bar can appear without a
  touch; not in the background), when an app window becomes key (never another SDK's window above
  the app), and at once after a rotation; and it rises above the keyboard.
- `triggers.floatingButtonInsets` and `Keroseen.floatingButtonInsets`: room
  the button keeps clear for a bar the SDK can't see, such as an app's own
  floating tab bar, at start or as it comes and goes. Negative sides count as
  zero, and the button stays on screen however large they are.
- The floating button remembers where the reporter drags it (its side and its
  height above the app's bars, one number in `UserDefaults`), settles against
  the nearer side, and stays inside the safe area.
- While the app's content is scrolled or dragged, the floating button fades to
  30%, and comes back once every scroll view around the touch has been still
  for a second, a scroll's momentum included; under Reduce Motion it changes
  at once, and under Reduce Transparency or Increase Contrast it doesn't
  fade. It reuses the tap trail's touch observer on the app's window
  (`isDragging` and `isDecelerating` for the scroll views): nothing is
  swizzled.
- VoiceOver's activate opens the reporter from every style, the edge tab's
  included, and each keeps the Large Content Viewer.
- `KeroseenReportButton` (SwiftUI), `UIBarButtonItem.keroseenReport()` and
  `UIAction.keroseenReport()` (UIKit): keroseen's button for the app's own
  navigation bar, toolbar or menu, a system glyph that opens the reporter. In
  a bar it's drawn as the bar's own buttons are, with the Large Content
  Viewer (and the pointer effect on an iPad), and masked (a grey block) in
  screenshots and recordings, checked on iOS 26. In a menu, the reporter
  waits up to 0.6 s for the menu to close before the screenshot, for any menu
  item that opens it, `showReporter()` included. A tap on "Report a problem"
  isn't recorded in the trail.
- The example app has tabs, a race-day list (with keroseen's button in its
  navigation bar when the floating button is off), a screen with its own
  floating bar that sets `floatingButtonInsets`, and a floating button style
  in Settings (or `KEROSEEN_BUTTON`); its Help menu has `KeroseenReportButton`.
  `FloatingButtonTests` (app-hosted) and `ButtonStylesUITests` (run by
  `scripts/e2e.sh`, which also checks the report sent from the Help menu)
  test the styles, placement against real bars, dragging, fading (a real
  swipe included), Reduce Motion and Transparency, VoiceOver, menus, landscape,
  and that no style is ever in a screenshot.

- App-hosted tests of the report flow (sending and each answer's banner,
  cancelling, the recording round trip, markup, voice notes, and which draft
  media is deleted when), the engine (settings fetched, cached and refreshed,
  quiet mode, the screenshot trigger, the first-run tip, silent reports'
  attachments, the upload limit), the overlay, the markup editor and the voice
  note recorder; UI tests of the check-and-send and "what's sent" pages. CI
  runs the UI tests against the mock API and fails when the SDK's line
  coverage over all three kinds of test drops below its floor
  (`scripts/coverage.py`, TESTING.md).

### Fixed

- The app's answer about its users (`setCollectionAllowed`) was in
  `UserDefaults`, which says nothing about a key it can't read: in a process
  launched before the device's first unlock a kept "no" read as no answer, so
  with `start(requireConsent: false)` the library collected. It's now a file
  of its own (`Application Support/io.keroseen.diagnostics.allowed`), with no
  protection class, so that launch can read and write it, and beside the SDK's
  folder rather than in it, so a backup keeps it. A missing file is no answer
  yet; any other error reading it means the answer isn't known, and until it's
  read (tried again at each of core's settings) the library collects, sends
  and deletes nothing. An answer an earlier development build kept in
  `UserDefaults` isn't read (no version with it was released). If `start` is
  called more than once, consent is required if any call asks for it; the
  first call won before. Tests in `DiagnosticsTests`; `PublicAPITests` holds
  that `start(requireConsent:)` has no default and no page calls it without.
- KeroseenDiagnostics' marks for MetricKit's reports (since when it has
  collected each kind, the launches' process IDs, the reports it has seen,
  and how far past payloads aren't read) were in `UserDefaults` too: once
  core had its settings, a launch before the device's first unlock found
  them empty, began "collecting since" again from then, and refused the
  crash and hang reports from before it. It lost reports; it never sent one
  it shouldn't. They're now a file in the library's folder (`.marks`, which
  backups leave out), with no protection class, which also holds the marker
  for a payload being read (a file of its own, `.reading`, before), read as
  the answer is: a missing file is no marks yet, any other error means they
  aren't known, and until they're read the library collects, sends, deletes
  and marks nothing (the app's "no" still deletes what was waiting). The
  answer and the marks are read again each time the app comes to the
  foreground or the network returns (core calls the library's hook there
  too), not only at core's next settings, up to an hour later. Marks an
  earlier development build kept in `UserDefaults` aren't read (no version
  with them was released): its next launch starts collecting again from
  then. A "no" given while the marks can't be read still ends "collecting
  since" once they're read, and so does a "no" then a "yes" given before
  `start` (which kept it before). A crash or hang report whose file can't be
  made (before the first unlock) isn't seen, and comes again at the next
  launch while MetricKit still lists its payload: nothing hands it over
  again in the launch that read it. A handled error recorded then is lost.
  Debug builds log a kept file that can't be read and marks that can't be
  kept. The library no longer uses `UserDefaults`, so its privacy manifest
  declares no required-reason API. Tests in `DiagnosticsTests` and
  `DiagnosticsEngineTests`, with the permission to read the file taken away.
- A second `start(requireConsent: true)` before core had its settings left an
  error recorded under the first call's `false` waiting in memory, and it was
  sent once the person agreed. It's dropped when consent becomes required.
- A launch before the device's first unlock (a background launch after a
  restart) deleted every queued report and said each was dropped: their
  records couldn't be read then, which counted as broken. A report is now
  deleted only when its record is missing or doesn't decode, or its
  `data.json` is missing; one that can't be read stays, with no event, and
  is loaded and sent when the app comes to the foreground: once, within the
  queue's limits. Tests: `QueueTests` and `EngineTests`, with the permission
  to read the record taken away (a Simulator has no data protection).
  Anything in the queue's folder not named as a report is (a stray file;
  only the SDK writes there) was taken for such a report, so the folder was
  read again at every foreground and network change: it's deleted.
  `QueueTests` also hold a report with no record, or no `data.json`,
  deleted; one loaded later past the age limit dropped as expired; and one
  loaded while another is being sent going after it, once.
- LICENSE names the copyright holder, ConductHQ Pty Ltd, not "keroseen".
- A refused key or bundle ID (`401`) kept the SDK quiet for an hour, across
  relaunches too, so the install steps' "force-quit and reopen the app"
  after fixing it did nothing. The next launch now asks again (quiet until
  the API answers, and again when the network returns if that ask fails);
  within one run, the hour holds, counted from the `401` (a report's `401`
  counted it from the last settings). A paused or switched-off project
  keeps its rules: quiet for the hour across launches. The settings cache
  remembers why it's quiet (`refused`); a cache written before that reads
  as not refused.
- A tip that appeared while the mask preview was up (the first-run tip, just
  after launch) took the preview down at once instead of after its three
  seconds.

### Changed

- Video players show in screenshots and recordings, by default, where an
  `AVPlayerLayer` was masked whole: a view's own, `AVPlayerViewController`'s
  and SwiftUI's `VideoPlayer`'s (both keep their video in one, with nothing
  else that's masked), and Live Photos while they play. An app's video is
  nearly always its content, and a video header came out as a grey block the
  width of the screen. `privacy.maskVideo: true` masks them as before, with
  `keroseenShowContent` to show one. `privacy.maskMedia` still masks camera
  previews, `AVSampleBufferDisplayLayer`, Metal and OpenGL layers and
  `MTKView`, so the video calls drawn with one of those, on by default. It's
  by layer: a live stream played through `AVPlayer` shows unless it's marked
  private or `maskVideo` is on, and a call or camera drawn into image views
  isn't recognised, as before. The two options are separate, so
  `maskMedia: false` no longer decides about video players. What's masked in, under, over or beside
  a video stays masked (a view holding a player's layer and a camera's is
  masked whole), and a private marker masks a video whatever the options say.
  A binding's capture hook gets `CaptureRequest.maskVideo`; its `maskMedia`
  no longer covers video players a hook can tell apart. Copy-protected video
  is blank, and a device's drawing of a playing video is still to check
  (README, RELEASING.md). Tests: `MaskScannerTests`, `ConfigTests`, and
  `PixelTests` with a playing video, AVKit's players and a recording. Size:
  FOOTPRINT.md.
- The reporter's on-device id (`guest_token`) is in the app's own container,
  as keroseen-android's is, not the Keychain, where it outlived the app and
  (no access group was set) could be shared with the developer's other apps.
  It's a file in the SDK's Application Support folder (excluded from backups,
  readable after first unlock), still made at the first report and still used
  only for reports: so a reporter can follow theirs, and so keroseen can limit
  how many one reporter sends. It goes when the app is deleted. A file that
  can't be read (the app launched in the background before the first unlock)
  is never replaced: a report made then goes without the id. Two first reports
  made at once now both carry the same id (the second carried none). An app
  extension has a container of its own, and can't make a report (that takes
  the app's window). The Keychain code is gone; an id an earlier development
  build left there is neither read nor removed (no version with it was
  released, and the lookup would also find one shared with another app).
  Tests: `IdentityTests`, and one in `EngineTests`. It takes 488 bytes off
  core's binary and about 200 off its download (FOOTPRINT.md).
- **Source break before the first release:**
  `KeroseenDiagnostics.start(requireConsent:)` has no default value, so
  `KeroseenDiagnostics.start()` no longer builds: each app writes `true`
  (nothing until `setCollectionAllowed(true)`) or `false`. An app with users
  in the EU should pass `true`.
- Network calls the `URLSession` helper recorded while the defaults stood
  in for the project's first settings (nothing saved yet, at the first
  launch, offline included) are dropped if those settings say keroseen is
  off for the project (paused, switched off, or its key refused), as a
  binding's are, and the network log is checked under its lock, so none
  lands after that answer. Before, they stayed in memory and went with a
  report if the project came back on within the run.
- Network call addresses lose `;name=value` path parameters
  (`https://h/app;jsessionid=ABC/x` is kept as `https://h/app/x`), as
  keroseen-android's do.
- KeroseenDiagnostics' scrubbing cuts an error's text to four times its
  limit first (without a word cut through), and its email rule starts only
  where a run of its characters does: a long run with no `@` was quadratic
  (20,000 characters took 3.9 seconds, on the caller's thread). Same
  results, but for a word the cut goes through, which is left out.
- `ISOTime.string` isn't inlined (five callers), which with the bindings'
  network calls written for size keeps core's binary in its 16 KB pages
  (FOOTPRINT.md). With both libraries, Xcode 26.3's build of the app is a
  16 KB page more: KeroseenDiagnostics read 84.3 KB over core before its
  crash and hang reports, and 119.6 KB with them. CI's Xcode (26.6) keeps
  the pages: 103.5 KB of its 110, and core 458.8 KB of download of its 460.
  No budget changed.
- Core keeps the config's `diagnostics` switches with its cached settings,
  and gives KeroseenDiagnostics what it needs through a seam of plain values
  (2.1 KB of code; about 447 of 450 KB of download in CI, by Xcode 26.3's
  reading; FOOTPRINT.md). No budget changed. The coverage floor is 94.8%
  (94.92% with the library's code counted).
- Core is 17.3 KB of code smaller (17,760 bytes of `__TEXT`), with no change
  in what it does or sends:
  `L10n.string` and the config cache's `load` and `save` aren't inlined,
  `Equatable` that only tests used came off five internal types, and the
  `diagnostics` switches' keys are cases of the config's `CodingKeys`. The
  seam had taken CI's binary a 16 KB page over its 1100 KB budget (1102.4
  KB); with Xcode 26.3 core now adds 1087.0 KB of binary (from 1103.0) and
  450.0 KB of download (from 457.5), about 439 KB in CI (FOOTPRINT.md). No
  budget changed.
- The package's unit tests run from its own scheme, `Keroseen-Package`: with
  two library products, `-scheme Keroseen` has no test action.
- `CaseIterable` and `Equatable` that only tests used came off several internal
  types, and `Keroseen.Severity` and `Keroseen.LogLevel` aren't `CaseIterable`:
  it saved about 4 KB of download, which the device profile needed.
  Download budget unchanged at 420 KB; 0.1.0 adds 418 KB.
- The floating button is `.compact` by default, in the app's colours, where
  it was Settings › Branding's 58-point circle 90 points above the safe area
  (`.branded` keeps that look). `accentColor` colours its icon again.
- `triggers.floatingButton` is a style, not a `Bool`. `true` and `false`
  still build, deprecated: `true` is `.compact`, `false` is `.off`. Code that
  reads it as a `Bool` needs `!= .off` (README: From `floatingButton: Bool`).
- The first-run tip sits above the floating button and the app's bars, where
  it could sit on a tab bar.
- Size: the floating button's styles, placement, fading and
  `KeroseenReportButton`, with their reviews' fixes, are about 36 KB of code.
  The report sheet reads the text size, and its main button whether it's
  enabled, from its draft instead of two `@Environment`s, which saved a
  16 KB page of binary. Merged with main's core (its trims included), with
  Xcode 26.3, the download goes 450.0 → 467.6 KB added, about 457 of 460 KB
  in CI, and the binary 1087.0 → 1107.0 KB, one more 16 KB page: 1106.4 KB
  in CI (run 43987026516), over the 1100 KB budget (FOOTPRINT.md).
- Download budget raised for the floating button's styles, placement, fading
  and `KeroseenReportButton`, about 36 KB of code (approved 2026-11-16): 450 →
  460 KB (it was 440 until the bindings' hooks), in CI's terms
  (`scripts/footprint.sh`, FOOTPRINT.md).
- Binary budget raised for the same work (proposed 2026-11-17 and kept when
  PR #3 merged that day): 1100 → 1120 KB, in CI's terms.
  CI read 1106.4 KB, one more 16 KB page of `__TEXT` than main; raising by
  that page and 4 KB more was chosen over trimming about 12 KB of working
  code to give the page back, which the next change would likely take again.
- The coverage floor stays at main's 94.8%: some lines run only when timing
  allows, so clean runs vary by about a quarter of a point (94.98% to 95.45%
  on the button's branch; 95.91% merged with KeroseenDiagnostics; TESTING.md).
- The sheet's small secondary text (the footer, "Grey blocks are hidden…",
  the switches' details, the check step's notes and "What's sent") is at
  least 4.5:1 on its backgrounds in light and dark, WCAG AA for small text,
  and still quieter than body text. The system's secondary label is about
  3.4:1 on white.
- The sheet at the accessibility text sizes: the header's Cancel or Back goes
  above the title instead of running into it; the note's editor grows with
  the text, so its placeholder isn't cut off; Mark up, Record screen and Talk
  instead come before the screenshot, which is kept short, so they stay above
  the fold; the action icons' column, the switches' details and the main
  button grow with the text. `SheetLayoutUITests` (run by `scripts/e2e.sh`)
  checks it at the largest size.
- "See everything that's sent" shows the device profile's readings as
  ranges (how many readings, free memory low to high, heat from nominal to
  critical) where it said only "Memory and heat over the last minute", and
  its device lines ("Low Power Mode", "MB memory free", "MB storage free")
  come from `Localizable.strings`.
- On an iPad the sheet keeps to a readable column (560 points, centred)
  instead of rows stretched across its whole width, and its screenshot is
  about 180 points wide (256 tall), where a phone's stays 118: the width
  comes from the shot's own shape.
- Size: the changes for text size, the iPad, the profile's ranges, `accepts` and
  the button came to 24 KB of code at first (with Xcode 26.3, 34 KB more binary
  and 12 KB more download than main); written again, they're 13 KB of code and
  6 KB of download, in the binary's same 16 KB page. In SwiftUI an `@Environment`
  or `@ScaledMetric` in a view costs about 2 KB of code, and a generic modifier
  of our own about 1.4 KB per view it's used on; so the sheet reads the text
  size once, in `ReportFlowView`, and hands it down, takes line heights from
  `UIFont`, sets its width once at the root, and sizes the screenshot from its
  own shape rather than the size class. No budget changes: CI (Xcode 26.6)
  measured main at 428 of 440 KB.
- Download budget raised 440 → 450 KB for the bindings' hooks (7.4 KB of
  download, 10.9 KB of code, with Xcode 26.3: about 445 KB in CI, where
  main was about 438). Written smaller first (plain values instead of a
  `Binding` type, callbacks instead of async calls inside the SDK: 13.2 →
  7.4 KB); what's left is the capture hook's call and timeout, redrawing its
  answer with its masks, the report paths taking their screenshot through a
  callback, and the identity. The binary budget is unchanged: about 1086 of
  1100 KB in CI. Approved when the bindings' hooks merged (2026-11-07), over
  dropping the change to keep 440 KB.
- Budgets raised for the button's branding, about 22 KB of code (colour
  parsing, the widget's icons as drawing data, the uploaded icon, and the
  style through config and settings): download 420 → 440 KB (0.1.0 adds 438 KB
  with Xcode 26.3, about 8 KB less with CI's 26.6) and binary 1024 → 1100 KB
  (1069 KB: the binary grows in 16 KB pages). The icon parser lives in the
  tests, not the SDK, and the style keeps the uploaded icon as text: both
  saved binary.
- The privacy manifest no longer declares file timestamps (`C617.1`): the SDK
  reads none. `scripts/check-privacy-manifest.py` counted `resourceValues`,
  which the SDK uses for file sizes and free storage, as a timestamp read, so
  it could never flag that entry as unused; it now matches timestamp APIs only.
- `scripts/footprint.sh`, `scripts/e2e.sh` and `scripts/e2e-staging.sh` use the
  Xcode `xcode-select` picked (in CI, the newest), as the test steps do, unless
  `DEVELOPER_DIR` is set. They used `/Applications/Xcode.app`, so CI's
  footprint could be measured with a different Xcode from its tests.
- `scripts/e2e.sh` gives each run a project key of its own (so it never starts
  from settings an earlier run cached), also runs `SheetLayoutUITests`, and
  builds in `DERIVED_DATA` when that's set.

- `KeroseenDiagnostics`' download budget raised 40 → 55 KB for MetricKit's
  crash and hang reports: 15.4 KB of download (36.4 → 51.8 KB, 53,005 bytes,
  with Xcode 26.3) for about 25 KB of code, the reduction about 20 KB of it
  (each stack's path, order, caps and checks; the item; the exception; the
  report's build and device; the deep-JSON fallback and the client id), the
  collecting mark and seen list about 2.5 KB, the subscriber about 2.5 KB
  (FOOTPRINT.md, from a linker map). Trimmed by about 2.5 KB of code first;
  three other rewrites came out larger. 40 KB was the plan's estimate, from a
  draft without these checks. The binary, 101.8 KB, stays inside its 110 KB.
  Approved on 1 Dec 2026. After the review's fixes (the collecting
  marks per kind with the launches' pids, reading the dictionary instead of
  JSON) it's 54.0 KB of download and 101.6 KB of binary. The guard against
  MetricKit's serializer (the Objective-C shim and the reading marker) takes
  it to 55.6 KB of download (56,898 bytes), 0.6 KB over, and 102.9 KB of
  binary (105,416 bytes; 1,416 bytes left in `__TEXT`'s last page). Its first
  version, which also remembered a payload that threw by a key of its own,
  was 57.1 and 119.4 KB (a 16 KB page more). The re-check's fixes (the
  serializer sent from the shim, the time-based marker, the crash-only pid
  rule, the client id from the threads) take it to 56.2 KB of download
  (57,547 bytes), 1.2 KB over, and 103.7 KB of binary (106,208 bytes; 400
  bytes left in `__TEXT`'s last page); the final check's (the skip mark for
  past payloads only, the marker's time in whole seconds, the past list's
  log) to 56.3 KB (57,628 bytes), 1.3 KB over, the binary unchanged with 208
  bytes left in that page. The download budget is raised 55 → 57 KB for
  the guard (approved on 1 Dec 2026); the binary budget stays 110 KB.

### Documented

- README and PRIVACY-LABELS.md: not for apps directed to children, Apple's
  Kids Category included; `Keroseen.report(...)` sends a report without the
  person choosing to, at the app's instruction; a voice note is transcribed
  only if keroseen's service does it for the project. PRIVACY-LABELS.md: the
  on-device id isn't shown to the reporter, and it has two uses; crash data
  with the project's exception messages on is linked, as a handled error's
  free text is, and not linked without them.

- What the Simulator shows after `start()`: the floating button once the
  settings arrive, if the project turns it on; no shake (no accelerometer);
  no `memory_free_mb`. And that `Keroseen.report`, like the rest of
  `Keroseen` but `log`, `identify` and `instrument`, is main-actor-only.

- `scripts/e2e.sh` fails when a UI test fails (before, only the check of what
  the mock received could fail it), and with `RESULT_BUNDLE` it records
  coverage.

### Not in this release

- keroseen-react-native has no `maskVideo` option yet: its `OptionsMapping`
  maps `maskMedia` only, so once its vendored copy of this SDK is bumped, a
  React Native app's videos (`react-native-video`, `expo-video`) show and can
  be masked only one by one, with the private marker. Add the option, its
  test and its README rows in the same bump.

- Follow-ups for the bindings' network calls: a report built before the
  first answer that says keroseen is off is still sent later (as for every
  report, not only its network calls); and a binding can't ask whether
  bodies are wanted or what the cap is, `NetworkBody` has no size for a body
  it doesn't pass whole, and it's a tuple (an Objective-C face will need a
  type).

- Core's config cache writes in order. Each answer, and a report's `401`,
  saves it in a detached task, and those run in no set order, so an earlier
  save can land last (a hosted test caught it on a busy CI runner, and now
  waits for each save). Two answers are a minute apart at least; an answer
  and a report's `401` close together could leave the cache saying on
  rather than refused, so the next launch starts on and goes quiet again at
  its first refused post. A serial queue for the cache's reads and writes
  fixes it, once core's download budget has room for it (this release's CI
  figure is in FOOTPRINT.md).

- A crash handler in core, so core's privacy manifest declares no crash data
  (`KeroseenDiagnostics`' crash reports are Apple's, from MetricKit, and its own
  manifest declares them).

[Unreleased]: https://github.com/keroseen-io/keroseen-ios/compare/0.1.0...HEAD
[0.1.0]: https://github.com/keroseen-io/keroseen-ios/releases/tag/0.1.0
