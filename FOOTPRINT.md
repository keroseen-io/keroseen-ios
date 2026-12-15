# What keroseen adds to your app

Measured by `scripts/footprint.sh`, in CI on every push, against budgets the
build fails over. Run it yourself to check these numbers.

## Size

Two otherwise identical apps, one with the SDK, archived for a device
(Release, arm64, unsigned). These are CI's numbers for 0.1.0: run
47975761248 on the release's code (4d6baa4, the release PR), with Xcode 26.6
on GitHub's macos-latest runner. Main before the release merged the voice
line (eaa1218, run 47787754027) read 1174.8 KB with keroseen and 458.5 KB of
download added: the voice line's 0.8 KB with Xcode 26.3 (below) is within a
zipped size's run-to-run movement in CI. The figures for 0613476 (run
41450066651) that the notes below start from were 1053.0 KB of binary,
1076 KB installed and 434.6 KB of download added.

| | Without | With keroseen | Added | Budget |
|---|---|---|---|---|
| App binary | 68.6 KB | 1174.9 KB | 1106.2 KB | 1120 KB |
| Install (.app on disk) | 80 KB | 1208 KB | 1128 KB | none |
| Download (.app zipped at maximum compression) | 7.8 KB | 465.7 KB | 457.9 KB | 460 KB |

- "Download" is a stand-in for the App Store's compressed download, which needs
  a signed App Thinning report. The App Store's figure for your app will differ.
- Most of it is code: the report sheet's SwiftUI views and the recorder. The
  resource bundle (strings and the privacy manifest) is 24 KB.
- Your Xcode may read differently. Xcode 26.3 measures more than CI's 26.6:
  for 0613476, 1069.6 KB added to the binary and 444.9 KB to the download,
  16.6 and 10.3 KB more. So compare a change against main on the same Xcode,
  not against this table, and go by CI's run for the budget (26.3 reports the
  download over it). The zipped size moves by a KB or so with any change.
  Raising a budget takes a reason in the CHANGELOG.
- The binary is laid out in 16 KB pages, so its size moves in steps.
- 0613476 includes the fixes from the 2 November review: 6.7 KB of download
  since a1c37b0 (427.9 KB added, CI run 41431963240).
- Masking camera previews, video and Metal views (5 and 6 November, with the
  fixes from its review) adds 3.1 KB to the download and 0.2 KB to the binary,
  in its same 16 KB page: with Xcode 26.3 on a Mac, 0613476 adds 444.9 KB to
  the download and this change 448.0 KB (binary 1069.6 → 1069.8 KB), of which
  the review's fixes are 1.4 KB; the re-review's two fixes add 68 bytes of
  code, and the fix for views placed straight on a view's layer 204 more,
  and leave both figures as they were. Less the 10.3 KB that 26.3 reads
  over CI, that's about 438 of 440 KB in CI: inside the budget with about
  2 KB to spare, so the next change of this size needs a budget decision, and
  CI's next run gives the figure. `Keroseen.start()` took 0.1 ms on the main
  thread in the hosted test, and the example app's launch was 1.000 s with it
  and without (iPhone 17 Simulator, iOS 26.3).
- The hooks for keroseen's React Native and Flutter bindings (7 November)
  add 7.4 KB to the download and 10.9 KB of code, which takes the binary over
  two more of its 16 KB pages: with Xcode 26.3 on a Mac, main (88bfab2) adds
  447.9 KB to the download and 1069.8 KB to the binary, and this change
  455.3 KB and 1102.4 KB. Less what 26.3 reads over CI, that's about 445 KB
  of download in CI, over the 440 KB budget, so the budget is 450 KB
  (CHANGELOG), and about 1086 KB of binary, inside its 1100 KB. Written first with a `Binding` type and async calls
  inside the SDK, they were 13.2 KB of download: an enum's `Hashable` and
  `RawRepresentable` witnesses and a struct's value witnesses cost about
  2.6 KB of code, and a continuation, an async capture and their suspension
  points about 6 KB. Plain values and callbacks took it to this; what's left
  is the capture hook's call and timeout (2.7 KB of code), redrawing its
  answer with its masks (1.4 KB), the report paths taking a screenshot
  through a callback (1.4 KB), and the identity, `accepts` and the check
  step's line (about 3 KB).
- Asking again at the next launch after a refused key (7 November) adds
  1.0 KB of code (the cache's `refused`, the engine's few lines): with
  Xcode 26.3, main (194e618) adds 1,128,888 bytes of binary and 466,291 of
  download, and this change 1,129,040 and 467,335, in the binary's same
  16 KB pages. The zipped size moves by a KB or so with any change, so CI's
  next run gives the figure: about 446 of 450 KB.
- The seam for KeroseenDiagnostics (7 November, on the change above) adds
  2.1 KB of code to core: a hook, the engine's identity and switches as
  plain values, the screen the app named, and the config's `diagnostics`
  read one switch at a time and kept as a bit field. With Xcode 26.3 core
  then adds 1,129,512 bytes of binary and 468,526 of download (main:
  1,128,888 and 466,291), still in the binary's same 16 KB pages: about 447
  of 450 KB of download in CI. Making core's own types `package` for the
  library to use cost about 7 KB of code, so the library has small copies of
  the few it needs instead; an enum for the switches' keys cost 2 KB, a
  struct 0.6 KB (they're now cases of the config's own `CodingKeys`: below).
  Core's `__TEXT` grows about 3.2 KB with both changes, and CI's run
  (42359087642) read 1102.4 KB of binary, a 16 KB page over its budget, and
  446.7 KB of download.
- Trimming core back under the budget (7 November, on the changes above),
  with no change in what it does or sends: 17,760 bytes (17.3 KB) less in
  `__TEXT`, found with linker maps (`-Wl,-map`), each cut measured on the
  one before.
  - `L10n.string` isn't inlined: its 138 copies (the bundle's lazy load and
    the lookup's eight arguments) were 7,840 bytes.
  - `Equatable` that only tests used came off `QueuedReport`, `StoredFile`,
    `MultipartForm.Part`, `HTTPResult` and `ConfigFetchResult`: 6,936 bytes,
    and 40 of `__DATA_CONST`.
  - The config cache's `load` and `save` aren't inlined (each was copied into
    two or three tasks): 1,432 bytes.
  - The `diagnostics` switches' keys are cases of the config's `CodingKeys`,
    not a struct of their own: 1,552 bytes, and 128 of `__DATA_CONST`.

  With Xcode 26.3, core now adds 1,113,040 bytes of binary and 460,783 of
  download (before, measured again in the same way: 1,129,512 and 468,519),
  a page less: 1087.0 KB of binary, and about 439 KB of download in CI. The
  library's figures barely move: 68.4 KB of binary, and 38,509 bytes of
  download (37.6 KB; before, measured again: 37,917). In 26.3's build the
  bindings' hooks took two segments over a page boundary, `__TEXT` and
  `__DATA_CONST`; in CI's only one, so the seam most likely took the other.
  Both are now back: `__TEXT`'s code ends 13.5 KB before main's (194e618)
  did, and `__DATA_CONST` is main's size to the byte. (`__TEXT` ends with a
  133-byte `__oslogstring`, SwiftUI's warning for an `@Environment` read
  outside a view, which the linker puts on a 16 KB page of its own.)

- **Download budget raised to 460 KB** (from 450; 440 before the bindings'
  hooks), approved 2026-11-16, for the floating button's styles, its
  placement and fading, and `KeroseenReportButton` (16 and 17 November, with
  their reviews' fixes): about 36 KB of code, about 7.8 KB placement (the
  app's bars, safe area and insets), 4.7 KB keroseen's own button (SwiftUI
  and UIKit), 3.5 KB the button's looks, 3.1 KB fading, 1.8 KB dragging and
  remembering, and 15 KB the reviews' fixes (waiting for a menu, the
  keyboard, the once-a-second look, the shared window rule), the overlay's
  state, type metadata and wiring. On its own branch (from 88bfab2) it added
  17.9 KB of download with Xcode 26.3, and the reviewer's trims took a 16 KB
  page of binary back (the sheet reads the text size and its buttons'
  enabled state from the draft rather than two `@Environment`s).

  Merged with main (3ef7cf9, with the bindings' hooks, the refused-key
  re-ask, KeroseenDiagnostics' seam and core's trims), with Xcode 26.3 on a
  Mac: main's core adds 460,783 bytes (450.0 KB) of download and 1087.0 KB
  of binary; with the button, 467.6 KB and 1107.0 KB (+17.6 KB of download;
  +20.0 KB of binary, one more 16 KB page of `__TEXT`, since core's code
  grows 33.4 KB and main's trims had left 21.3 KB free in its last page,
  plus 4 KB of `__LINKEDIT`). `__DATA_CONST` and `__DATA` keep their pages.
  - Download: less the 10.3 to 10.8 KB that 26.3 reads over CI, about 457 of
    460 KB in CI.
  - Binary: 26.3 reads 1107.0 KB. CI's run 43987026516 (Xcode 26.6) read
    1106.4 KB, the same pages, one 16 KB page over the 1100 KB budget. The
    budget is raised to 1120 KB, that page and 4 KB more, rather than
    trimming about 12 KB of working code to give the page back (CHANGELOG).
    Download in that run: 457.2 of 460 KB.
  - KeroseenDiagnostics, over core with the button: 68.4 KB of binary and
    36.4 KB of download (budgets 110 and 40 KB).

  Launch is unchanged: back to back on this Mac's iPhone 17 Pro Simulator
  (iOS 26.3, five launches each), main (88bfab2) added −2 ms and the button
  35 ms, inside the noise (4 to 6% spread); `start()` does no more at launch
  than read one more `UserDefaults` key on its utility queue.

- The bindings' network calls (`Keroseen.recordNetworkCall`, 19 November,
  with its review's fixes) add 3.5 KB of code, and outlining `ISOTime.string`
  (five callers) takes some back: with Xcode 26.3 on a Mac, main (58ce39a)
  adds 1,133,552 bytes of binary and 478,856 of download, and this change
  1,133,944 (+392, all `__LINKEDIT`) and 480,323 (+1.4 KB). The binary keeps
  its 16 KB pages: `__TEXT` had 4,296 bytes free in its last page and has
  752 left, so the next change of 0.75 KB of code takes a page, over the
  1120 KB budget. No budget changed; about 459 of 460 KB of download in CI,
  which CI's next run gives. Merged with main's crash and hang reports, CI's
  run 46751074168 (Xcode 26.6) read 1106.8 KB of binary and 458.8 KB of
  download for core, so the next 1.2 KB of download needs a budget decision.
  - The review's fixes were 0.9 KB of that: a long error cut before its
    patterns run, `;` path parameters dropped, an address trimmed and its
    scheme checked before it's parsed, the network log checking every call
    under its lock, and a failed first ask leaving the settings unknown.
  - KeroseenDiagnostics' scrubbing, cut first in the same way, takes the app
    with both libraries a 16 KB page over (its `__TEXT` by 672 bytes, with
    core's growth): the library reads 84.3 KB of binary over core (68.4 KB
    before) and 37.5 KB of download (36.4), against its 110 and 40 KB.
  - Written first, it took 7.1 KB and a page (1124 KB, over the budget),
    found with linker maps: each inlined `replacingOccurrences` was about
    190 bytes (one wrapper, not inlined, makes each call about 20); parsing
    an address with `Substring` searches 2.3 KB (regular expressions through
    Foundation instead); a separate buffer for calls made before the
    settings are known, flushed in order, 1.1 KB (the network log itself
    holds them, and the first answer that says keroseen is off empties it);
    and a fifth field in `NetworkLog.Settings` that took its layout from 24
    to 25 bytes, 0.15 KB of value witnesses (it sits beside the other flags).
- The reporter's on-device id in a file instead of the Keychain (3 December)
  takes about 90 bytes of code off core: with Xcode 26.3 on a Mac, main
  (e31ad44) adds 1,133,944 bytes of binary and 480,321 of download, and this
  change 1,133,456 (-488, in the same 16 KB pages) and 480,115 (-206). Written
  first with `SDKPaths`' URL captured by both report tasks and
  `String(decoding:)`, it took 2.2 KB of code and a page: the file's path as a
  `String`, read in one place, and `String(contentsOfFile:)` brought it back.
  With `KeroseenDiagnostics.start(requireConsent:)`'s default gone, the library
  reads 122,456 bytes of binary over core (-8) and 57,672 of download (+127).
  No budget changed.
- Showing video players by default, with `privacy.maskVideo` (3 December, on
  the change above): with Xcode 26.3 core adds 1,133,568 bytes of binary (+112,
  in the same 16 KB pages; 444 bytes more code, and about 220 bytes left in
  `__TEXT`'s last page) and 480,268 of download (+153). The library reads
  122,464 bytes of binary over core (+8) and 57,836 of download (+164). With
  the change above core is still 376 bytes of binary and 53 of download under
  main's. No budget changed.
- Saying a voice note is turned into text only where keroseen transcribes
  voice notes (26 November: the settings' `voice_transcription`, and the
  check step's voice row without its line otherwise) adds 538 bytes of
  download and 8 bytes of binary, in its same 16 KB page: with Xcode 26.3 on
  a Mac, main (58ce39a) adds 478,862 bytes of download and 1,133,552 of
  binary, and this change 479,400 and 1,133,560. 26.3 reads both over the
  460 KB download budget (468 KB, main and this change alike), as above;
  CI's Xcode is the budget's judge. Launch: 1.009 s with `Keroseen.start()`
  and 0.994 s without (iPhone 17 Simulator, iOS 26.3, five launches each).
  - Merged with the change above (PR #8 at c66bb0c, 3 December), with Xcode
    26.3: #8 alone adds 1,133,552 bytes of binary and 478,279 of download,
    and with this change 1,133,552 (the same 16 KB pages) and 479,119 (+840).
    Against main (e31ad44: 1,133,944 and 480,280), core is 392 bytes of
    binary and 1,161 of download smaller. KeroseenDiagnostics over core:
    122,672 bytes of binary (as #8's) and 58,629 of download (#8's 58,222,
    main's 57,589; a zipped size moves by a few hundred bytes with any
    change). 26.3 reads core's download (468 KB) and the library's binary
    (120 KB) over their budgets, as it reads main's (469 and 120 KB); CI's
    Xcode is the judge. No budget changed. Launch: 1.129 s with
    `Keroseen.start()` and 1.243 s without (the same Simulator, noise).

## KeroseenDiagnostics

The crash reports and handled errors library, a product of its own: what it
adds to an app that already has core. `scripts/footprint.sh` measures a third
app with both and holds the library to its own budget, the plan's (§ 6 of
docs/crash-reports.md in the keroseen repo). CI's numbers for 0.1.0: run
47975761248 on the release's code (4d6baa4), with Xcode 26.6 on GitHub's
macOS runner (main before the voice line, eaa1218, run 47787754027, read
56.9 KB of download added; run 46751074168 on 6646e44, the bindings' network
calls merged with the crash and hang reports, read 103.5 KB, 112 KB and
56.4 KB added). Xcode 26.3 on a Mac reads the binary a 16 KB page more
(below):

| | Core | With the library | Added | Budget |
|---|---|---|---|---|
| App binary | 1174.9 KB | 1278.5 KB | 103.7 KB | 110 KB |
| Install (.app on disk) | 1208 KB | 1320 KB | 112 KB | none |
| Download (zipped .app) | 465.7 KB | 523.1 KB | 57.4 KB | 57 KB |

- **The download is at its budget.** The check rounds to whole KB, so 57.4 KB
  passes as 57, and it fails from 57.5 KB: about 100 bytes are left, less than
  a zipped size moves with an unrelated change. The next change to the
  library may need either a trim or a raise to 58 KB, with its reason in the
  CHANGELOG.

- It links MetricKit, a system framework, which an app with the library loads
  at launch whether or not the project has crash reports on. The script fails
  if an app with core alone links it (`otool -L`). Its resource bundle (the
  privacy manifest and the bundle's Info.plist) is 4.2 KB, 8 KB on disk.
- Written first with `Codable` wire types, a network monitor and Swift's
  sorting and dictionaries, it was 131.7 KB of binary and 59.2 KB of
  download; JSON built with `JSONSerialization` (about 15 KB of code less),
  items kept on disk as the JSON they're sent as and joined into a post,
  `allowsExpensiveNetworkAccess` for Wi-Fi only, and classes for the values
  passed between threads brought it to 68.4 KB of binary and 36.4 KB of
  download (with handled errors only).
- **MetricKit's crash and hang reports** (1 December) add 33.4 KB of binary
  (two more 16 KB pages: 68.4 → 101.8 KB) and 15.4 KB of download (36.4 →
  51.8 KB; 53,005 bytes), with Xcode 26.3. In the linker map (`-Wl,-map`):
  - the reduction, about 20 KB of code: each call stack's path with its order,
    caps and checks 6.6 KB, the item 5.5 KB, the exception 2.6 KB, the
    report's build and device 1.2 KB, and the deep-JSON fallback, the heaviest
    path, the client id and reading the JSON about 3 KB;
  - the library's handling of a payload (the collecting mark and the seen
    list) about 2.5 KB, and the subscriber with its class about 2.5 KB.

  Taking the exception's fields from one table, the client id's bytes without
  a generic `Data` init and the seen list without ages took about 2.5 KB of
  code back. Three other rewrites (one loop over the thread groups, a unit
  converter for the hang's duration, a regular expression for the iOS version)
  came out larger and weren't kept. So the **download budget is 55 KB** (40
  before, the plan's estimate from a draft without the checks; approved on
  1 Dec 2026), the measured 51.8 KB and about 3 KB for CI's Xcode and
  small changes (CHANGELOG); the binary stays inside its 110 KB.
- The review's fixes (1 December) take it to 101.6 KB of binary (104,032
  bytes, in the same pages; `__TEXT`'s last page had 7.6 KB free) and 54.0 KB
  of download (55,344 bytes, +2.2 KB): each kind's collecting mark with the
  pids of its launches, a payload read only if its time can hold a report, a
  report seen once it's on disk, and the reduction reading
  `dictionaryRepresentation()`, which took out the deep-JSON fallback. About
  1 KB of download is left under the budget with Xcode 26.3.
- **The guard against MetricKit's serializer** (1 December): the Objective-C
  shim (268 bytes of its own) and the reading marker take it to 102.9 KB of
  binary (105,416 bytes) and 55.6 KB of download (56,898 bytes), **0.6 KB over
  the 55 KB download budget**: the budgets were left unchanged then, for the
  maintainers to decide. `__TEXT` is 63 pages of 16 KB with
  1,416 bytes free in its last. Its first version also remembered a payload
  that threw, by a key of its own built from MetricKit's objects (their times,
  counts and iOS 17 pids, whose arrays pulled in about 1.4 KB of generic Swift
  code): 119.4 KB of binary, one more 16 KB page, and 57.1 KB of download.
- **The re-check's fixes** (1 December): the serializer and the past payloads
  called from the shim, the marker holding a payload's time, the pid rule for
  crashes only and the client id from the threads as sent take it to 103.7 KB
  of binary (106,208 bytes) and 56.2 KB of download (57,547 bytes), **1.2 KB
  over the download budget** (the budgets were left unchanged then). `__TEXT` is still 63 pages, with 400 bytes free in its last.
  The final check's fixes (the skip mark for past payloads only, the marker's
  time in whole seconds, the past list's log in debug builds) leave the binary
  at 106,208 bytes, with 208 bytes free in `__TEXT`'s last page, and take the
  download to 56.3 KB (57,628 bytes). **The download budget is 57 KB** from
  here (raised from 55 KB for the guard, approved on 1 Dec 2026).
  First written, they took `__TEXT` into a 64th page (119.6 KB of binary):
  typing the shim's array of past payloads (so the importer bridges it rather
  than a generic cast), `NSString` and `NSNumber` for the marker's time, the
  threads array hashed as it is, and the launch pids kept as strings (read
  with `stringArray`, not a generic cast) brought it back.
- **The bindings' network calls, merged with the above** (1 December): the
  library is measured as the app with both less the app with core alone, so
  core's growth counts against it. With Xcode 26.3 their 3.2 KB or so of
  code, mostly in core, takes the app with both, which had 208 bytes free in
  `__TEXT`'s last page, 3,040 bytes into a 64th page: 119.6 KB of binary
  (103.7 before) and 56.2 KB of download, so a 26.3 build fails the binary
  budget locally, as it already did core's download. CI's Xcode (26.6) keeps
  the pages: 103.5 KB of binary and 56.4 KB of download (the table above).
  The budgets go by CI's reading, so none changed; CI's next page crossing
  (the crash reports' next step, most likely) is the time to decide one.
- **The review's fixes** (3 December: queued reports kept when they can't be
  read, the app's answer in a file), core and library, with Xcode 26.3 and
  against main (e31ad44, measured again in the same way: 1,133,944 bytes of
  binary and 480,277 of download for core, 122,464 and 57,592 for the library):
  core adds 1,133,552 bytes of binary (-392, in the same 16 KB pages) and
  478,287 of download (-1,990), 2.7 KB of code less; the library 122,672 of
  binary (+208) and 58,229 of download (+637), and the app with both is 1,354
  bytes of download smaller. The queue fix was 4.6 KB of code and a page at
  first: putting the queue's reports in order as they're loaded instead of
  sorting them took back 4 KB, and loading again through the network switch,
  not a switch and a method of its own, 2 KB. In the library
  `String.data(using:)` for the answer, not `Data(_.utf8)`, took back 1.3 KB.
  No budget changed.
- **The marks in a file** (4 December: the marks for MetricKit's reports in
  `.marks` rather than `UserDefaults`, the reading marker among them, read
  again at each foreground, and the re-check's lows), with Xcode 26.3 against
  c66bb0c measured again in the same checkout (core 1,133,552 bytes of binary
  and 478,288 of download; the library 122,672 and 58,221): core adds the same
  binary and 478,425 of download (+137: the queue's stray-file rule and the
  seam's call at the foreground, 192 bytes of code); the library 122,608 of
  binary (-64) and 58,431 of download (+210), though its code is 100 bytes
  smaller and its strings and selectors 280 (the keys lost their
  `io.keroseen.diagnostics.` prefix): the zipped size moves by a few hundred
  bytes with any change, and this code compresses less well than the generic
  array code it replaced. Written first (the marker still a file of its own,
  `keep` and the marks' write inlined, subscripts, the file's URL an optional
  for tests), the library's object file had 2.6 KB more code, and the
  download was 555 to 822 bytes more: the marker among the marks took back
  1.2 KB (for two writes of the marks each time a payload is read), `keep` and
  the write out of line 0.8 KB, and the rest 0.6 KB; one reader shared with the
  answer was larger. CI read the library at 57.1 KB for c66bb0c, so about
  57.3 of its 57 KB here (under the rounding). No budget changed.
- **The re-review's lows** (4 December, on c6addf1): a "no" given while the
  marks can't be read ends "collecting since" once they're read, and two
  debug-only logs (compiled out of Release builds). With Xcode 26.3, against
  c6addf1 in the same checkout: core unchanged; the library 122,608 bytes of
  binary (the same) and 58,528 of download (+97). Starting the source again
  after a report whose file couldn't be made, one more call, took the download
  to +210 with it, so it's left out (RELEASING.md: such a report can come at
  the next launch); writing `since` and `pids` once per pass rather than at
  each change was 84 bytes more code, so it isn't done either. No budget
  changed.
- Launch: the example app with `Keroseen.start()` and
  `KeroseenDiagnostics.start(requireConsent:)` took 1.017 s, without them 0.990 s (five
  launches each, iPhone 17 Pro Max Simulator, iOS 26.3), within the noise
  and the 300 ms budget, before MetricKit was linked. `KeroseenDiagnostics.start(requireConsent:)`
  does nothing on the main thread but queue its start; its URL session is made
  at the first post, and the MetricKit subscriber is added on its own queue once
  the project's settings say crash or hang reports are on (Apple: adding one
  is "safe to use in performance-sensitive code"). Launch with MetricKit linked
  and with the subscriber isn't measured yet: a Simulator gets no MetricKit, so
  it's a device check (RELEASING.md › MetricKit on a device).

## Launch

`Keroseen.start()` registers a few observers on the main thread (about a
millisecond) and does everything else on a utility queue. Launch of the example
app, five launches each with `XCTApplicationLaunchMetric`
(`scripts/footprint.sh --launch`), in the same CI run (47975761248), on its
iPhone 17 Pro Simulator (iOS 26.5):

| | Average launch | Spread (RSD) |
|---|---|---|
| With `Keroseen.start()` | 1.558 s | 6.1% |
| Without | 1.650 s | 7.6% |

The difference, 92 ms faster with keroseen, is within the noise (run
47787754027 read +23 ms and run 41450066651 −8 ms). The build fails if `start()` adds
more than 300 ms (five launches on a shared CI simulator vary by about 100 ms; a
hosted test holds `start()` itself to 50 ms), a budget wide enough for a
Simulator's noise and narrow enough to catch `start()` doing real work at launch.

**A Simulator isn't a device.** These haven't been measured on one yet, and
shouldn't be published as device figures until they have.

## While it runs

- **Shake:** the accelerometer at 25 Hz, only while the app is active and the
  shake trigger is on.
- **Device profile:** free memory and heat every five seconds, on a utility
  queue, kept in memory for a minute, only while the project is on and its API
  takes the profile (`accepts`). Off with `features.deviceProfile: false`.
- **Recording:** about 4 frames a second, only while the reporter records. Each
  frame costs one window draw on the main thread; encoding is off it, and a frame
  is skipped if the encoder is busy.
- **The mask scan:** a walk of the window's views, and of the layers that aren't
  a view's own, on the main thread: twice for each screenshot and recording
  frame, once for a skipped frame. Measured on this Mac's iPhone 17 Pro Max
  Simulator (iOS 26.3, an optimised build, the fastest of 101 scans), with
  camera, video and Metal masking off and on: 1,500 plain views, 2.0 and
  2.3 ms; 1,500 views with two loose layers each, 2.8 and 3.0 ms; one view with
  3,000 shape layers, 0.12 and 0.37 ms. Since the masking re-review the walk
  looks under loose layers with masking off too, for views placed by their
  layer alone: 0.6 ms more off and 0.3 ms more on for the 3,000 loose layers,
  0.12 ms more for the shape layers, and a few per cent for plain views. A
  Simulator runs on the Mac's CPU, so a device is slower: a few milliseconds a
  frame on a slow device with an unusually layer-heavy screen. Not yet
  measured on one.
- **The floating button:** while it shows (not while the reporter is open
  or recording), a look for the app's bars about once a second, half a
  second after each touch, and when a window becomes key. The once-a-second
  timer stops when the app goes to the background and starts again when
  it's back; while the app is inactive (Control Center pulled down) it skips
  the look. Each look is a walk of the view controllers, and of up to 4,000
  views that skips lists, on the main thread. 0.2 ms for 1,500 views on this
  Mac's iPhone 17 Pro Simulator (an optimised build, the fastest of 101),
  with a tab bar and a navigation controller: about 0.02% of the main thread
  at once a second. After content moves, a quarter-second timer until it has
  been still for a second. A report opened from a menu waits up to 0.6 s for
  the menu to close, checking every 50 ms.
- **Network helper:** only on the sessions you instrument.
- **KeroseenDiagnostics**, if you add it: nothing at launch but one hop to the
  main thread to read core's settings (and again each time they change).
  `record` reads the call stack on your thread (`callStackReturnAddresses`);
  turning it into binaries and offsets, the file write and the post happen on
  the library's utility queue, within about two seconds.
- **No crash handler, no signal handler, and nothing swizzled in Apple's
  frameworks.**
