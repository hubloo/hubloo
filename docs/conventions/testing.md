# Testing

- Every change comes with its tests. Go and the runner keep 90 % of statements covered
  (`make test-go`, `make test-runner`); the entry points and generated code are left out.
- Go: testify, the race detector, `t.Context()`, temporary directories (`t.TempDir()`, or
  `os.MkdirTemp("/tmp", …)` when a Unix socket needs a short path).
- A test that measures speed is built without the race detector (`//go:build !race`), which slows
  SQLite down tens of times; `scripts/coverage.sh` runs it apart, by its name, and CI in a job of
  its own, `go (speed)`.
- CI runs the race tests in five shards side by side, each package in the shard its import path
  hashes to (`scripts/coverage.sh race N/M`), then checks the threshold over their profiles together
  (`scripts/coverage.sh check`, the job `go (coverage)`). `go test` runs without `go vet`:
  `make lint-go` runs its analyzers, those `go test` would run among them, over every package and
  its tests.
- A test of a SQLite repository opens its database with `sqlitetest.Open`
  (`internal/database/sqlite/sqlitetest`): a copy of a database migrated once per test binary,
  since the migrations, each a transaction synced to the disk, would take most of its time under the
  race detector. A test of the migrations opens and migrates its own.
- Each interface has a contract suite that every implementation runs: a package
  `internal/<domain>/<domain>test` next to the interface (`internal/session/sessiontest`) whose
  `Run` takes a constructor.
- Left out of the coverage, since the tests of the implementations run them, and listed one by one
  in `scripts/coverage.sh`: the contract suites `keystoretest`, `serverkeytest`, `usertest`, `sessiontest`,
  `itemtest`, `eventtest`, `storetest`, `projecttest`, `commandtest`, `menutest`, `cardtest`, `tasktest`, `taskruntest`, `connectortest`,
  `historytest`, `importertest`, `inspectortest`, `workspacetest`, `worksitetest`, `searchtest`, `identitytest`, `executortest`,
  `directorytest`, `transporttest` and `pairingtest` (under `internal/<domain>/`), and the database of the SQLite tests,
  `internal/database/sqlite/sqlitetest`. A new suite is added to both lists; any other test helper
  counts.
- `internal/e2e` runs the whole service end to end, as `make test-go` does with every package: the
  real modules, a SQLite database in a temporary data directory and the real Unix socket, with the
  test binary standing in for `hubloo-runner`, `claude`, `remember` and the login shell of the user,
  as the tests of `internal/runner` do. A start waits for what the fake `remember` tells as long as
  every wait of the test (`PluggerOptions.Wait`, decorated). It
  drives a session through the API and the stream as the app does, and restarts the service on the
  same data. It never calls a model nor the network, and stays within a few seconds under the race
  detector.
- Swift: Swift Testing, in the packages of `swift/` (`DesignSystem`, `Kit`, `Features`) and of
  `apps/mac/` (`ServiceSetup`, `Notifications`), every one listed in `SWIFT_PACKAGES`
  (`make test-swift`). What touches macOS sits behind a protocol the tests replace with a fake:
  `ServiceInstaller` for launchd, `NotificationCenterClient` for the notification center.
- The tests of Kit run in release as well (`make test-kit-release`, the job `kit (release)` of
  CI): the app is built with the optimizer, which changes how some concurrent code behaves. Kit is
  optimized as in the app; the code of its tests is not (`-Onone` in release, `Package.swift`),
  since optimizing it would take most of the build and checks nothing of Kit.
  `make test-swift-release` runs them with the invariants of the conversation built in release
  (`make test-chat-release`, below), which a change to the chat passes before it is pushed: CI
  runs those in debug alone, a release build of Features taking its job past its time.
- CI tests Features in a job of its own, `swift (features)`, and the other packages side by side in
  `swift (packages)`, next to the build of the app, `mac (app)`; each job runs only when a file it
  checks changed, and stays under two minutes, but when the interface of Kit changes (a declaration
  added or changed, or the code generated from `proto/`): every module that imports Kit compiles
  again, and the macOS jobs take two to three minutes on the runners of GitHub, which the owner
  accepts. Features is built once, then its XCTest tests run in three processes beside its Swift
  Testing tests (`SWIFT_TEST_GROUPS=3`, read by `scripts/swift-test.sh`), dealt longest first by the
  time each took in the last run, which the cache of the job keeps (`.build/xctest-times`): the
  tests of one class may run in different processes at once, so a test shares nothing with the other
  processes either: no general pasteboard, no file at a fixed path. CI runs swift and xcodebuild in
  an environment that stays the same from one run to the next (`scripts/ci-env.sh`): both key the
  manifests they compiled on the environment, which the runner changes at every step.
- A Swift test never bounds by a short time what a busy machine delays: CI tests the packages side
  by side on a few cores, where a test may wait seconds for the main actor. It awaits a signal of
  the work it waits for, as the drawings of the bands of a row (`BandRenderer.drawingsLanded`), or
  reads its condition with `eventually` (`KitTests`, `FeatureTesting`), whose bound of thirty
  seconds only guards against a hang; a test that drives AppKit from the main thread runs the run
  loop with `runMainLoop` (`FeatureTesting`), under the same bound. In `Features`, `eventually`
  counts its own pauses rather than the clock: a test that lays a window out holds the main actor,
  the wait and the work it waits for alike, as long as a busy machine makes it last, a minute or
  more at background priority, and the scripted stream answers the pings of the client, which
  would otherwise drop a stream left quiet that long. A ceiling of five minutes on the clock still
  ends a wait that fails behind such a hold, or that reads an expensive condition. A sleep before
  an assertion, or a deadline of a few seconds, fails there. A test shares nothing the tests
  beside it write, which run in parallel in any order: the images of the rows, decoded once for
  the process, are kept by the item they belong to, so each test names its own items. SwiftUI
  edits the text fields of all its windows with one field editor, which a field taking the focus
  takes from any other window: the tests that put the caret in a field of SwiftUI run one at a
  time (`.serialized`, as `FocusTests.Search`).
- A test that drags something of the app over a window of a harness does it with `FakeDrag`
  (`FeatureTesting`), which makes the calls of AppKit without a drag session: a real one shows on the
  screen of the user and takes their pointer.
- The Swift tests read the English of the code, but for the packages of `SWIFT_BUILD_PACKAGES`,
  built by Swift Build so their catalogs are compiled: their tests ask for each language with an
  explicit locale, never the locale of the Mac they run on (swift-style.md, Strings and languages).
- Scripts: a script whose mistakes no test could undo, as the publication of a release, has a test
  next to it, `scripts/<name>_test.sh`, that runs it in a temporary repository against fakes of the
  tools it drives, put first on the `PATH`: never the network, a keychain, a signature or a
  notarization (`make test-scripts`). So does `scripts/ci-changes.sh`, which chooses the jobs of CI
  a change calls for: a job it skips wrongly shows no failure; the job `repo` runs its test. So do
  the checks of the string catalogs, `scripts/check-strings.sh` and `scripts/check-string-keys.sh`,
  which a catalog left unchecked would pass as quietly: `scripts/check-strings_test.sh` runs them on
  a target and a derived data of its own.
- Before pushing: `make lint` and `make test`.

## Visual checks on a virtual display

- A pull request that changes what the app draws or how it moves, the chat above all (its rows,
  scrolling, details, composer, zoom, the sizes of the window), shows it in the real app before it
  is reviewed: its author runs `scripts/visual-harness.sh smoke` and the scenario of the change,
  reads the captures, and says in the description what they showed. CI cannot: it needs the session
  of a Mac with a display.
- `make mac`, then `eval "$(scripts/visual-harness.sh start)"` (`--size 2560x1440` for a large
  display, `--lang fr`, `--app` for another build), which sets `HVH_RUN` to the id of the run, then
  `open-session <id>`, `scroll top|middle|bottom`, `wheel <lines>`, `toggle-detail [n]`,
  `send <text>`, `zoom in|out|reset`, `resize <w> <h>`, `key <combo>`, `click <x> <y>`,
  `drag <x> <y> <file>…` and `drop <x> <y> <file>…`, which drag files from another app over a point
  of the window (the drag goes to the view AppKit would give it, and stays there, for a capture,
  until another drag or a drop), `screenshot <file.png>`, and `stop`. `dump` prints the accessibility elements of the window, and
  `dump --hits` where a click acts in the rows of the conversation in view, with the views a row
  holds, as the detail of a tool, whose controls accessibility does not reach: `click` at the centre
  it gives presses one. A click needs no permission, on a view of SwiftUI, a menu or a popover too;
  `dump` and `press` reach the views of SwiftUI with Accessibility for the terminal alone. `open-tasks` shows the
  board of a space, the page of a task, its artefacts, its intention, a new chat for it, what
  its card opens, its sub-tasks as a graph, or a task just made,
  `drag-task` and `drop-task <id> <x> <y>` drag its card, `type <text>` types in the field with the focus and `theme light|dark|auto` changes the look of the
  app. `sessions` and `pick` find sessions;
  `smoke` opens five real ones, a long one and a compacted one among them, captures each at its top,
  middle and bottom, and sends a message into a short one, in a run of its own. An agent reads the
  PNGs. `dump`, `press`, `set-value`, `click` and `key` act on the window in front, or the sheet open
  on it: the settings once `key cmd+,` opened them, the main window otherwise; `screenshot` captures
  every window of the copy.
- `start --on <data folder>` shows a scratch service that runs already, started by hand with a runner
  on data of its own, to follow real agents in the app; `stop` leaves it running. Never the folder of
  the user, which the harness refuses.
- Every command acts on the run `HVH_RUN` names, and none falls back on another: agents in other
  worktrees run side by side, each its own display, service and copy, in a folder of its own under
  `$TMPDIR/hvh`, the user's alone.
- `start` creates a virtual display (CGVirtualDisplay, 1728×1117 points at 2×) nobody sees, clones
  the database of the Mac with its key, and starts a scratch `hubloo serve` on the clone: without a
  runner, so no agent ever runs; without connectors (`HUBLOO_NO_CONNECTORS`), so nothing is asked of
  GitHub on the rate limit of the user; on an empty history of Claude Code, so nothing of the user's
  is read or imported. It launches a copy of the app as a scratch instance (config.md): a bundle
  identifier of its own, the only kind of app that heeds the scratch arguments, no Dock icon, no URL
  scheme, signed ad hoc, launched in the background with its window on the virtual display: the copy
  moves each window there as AppKit orders it in, and shows none while the display is not listed;
  the supervisor checks its windows every 10 ms from the launch to 3 s after the first one, stopping
  the run on any off the display. macOS places the display as near a corner of the displays of the
  user as it may, wherever that is, never over one of them. A
  supervisor removes the display, the service, the copies and what macOS kept of the copy on `stop`,
  on a signal, or after an hour.
- Nothing touches the app of the user, its service, its data, the pointer or the keyboard focus. The
  commands act from inside the scratch instance, which captures its own windows: the harness needs
  no permission. The instance writes its answers and captures in the `out` folder of its run alone,
  never through a link, and `screenshot` moves a capture from there. With Accessibility, `dump` and
  `press` also reach the views of SwiftUI, which build their elements once a client of
  accessibility asks; the harness only reads whether it has the permission, never asks for it.
- Adding the virtual display, and removing it, reconfigures the displays of the Mac for a moment, as
  plugging a screen does: the screens of the user may redraw once. The display stands at a corner of
  their arrangement, where the pointer has no edge to cross onto it.
- macOS adds and removes displays only while the session is unlocked and awake, and keeps any display
  released past a lock until the session comes back: `start` refuses to run on a locked or sleeping
  Mac, and a display whose run stopped past a lock is released once it is unlocked.
  `scripts/visual-harness.sh cleanup`, once the Mac is unlocked, removes what runs whose supervisor
  died left behind, and the displays no live run holds; it never touches a live run.
- The window is never in front, so it draws as an inactive window. A message sent fails, without a
  runner. The clone and the captures hold the conversations of the user: they stay in the temporary
  folder of the user, and a capture is never committed.

## Cards

- A kind of card passes `internal/card/kindtest` (`kindtest.Show`, or `kindtest.Ask` for a kind that
  asks) before its own cases: the contract of a tool the agent can find and call, with a draft the
  app can draw and inputs refused in words the agent reads. It counts toward the coverage like any
  helper. The storage of the cards runs the contract suite `cardtest`.
- `CardShots` (`swift/Features/Tests/ChatTests`) renders the fixtures of the cards to PNGs in light
  and dark. It runs only when `HUBLOO_CARD_SHOTS_DIR` names a folder, since a test never writes a
  path of its own, and is skipped in `make test`. `colony run card-shots -- <element>` (or `all`)
  sets the variable to `.build/card-shots`. It is a check of looks the owner reads, not a test that
  fails on pixels.

## Performance of the chat

- `ChatPerformanceTests` (`swift/Features`) open a synthetic session of 2,000 items
  (`SyntheticSession`, in `FeatureTesting`) in a window, scroll it, stream an answer into it at the
  pace of a model (`LiveTextScript`, through `ScriptedStreamTransport`, so the text crosses the
  stream and the store as in the app), type in its composer and move its caret through a draft of 500 lines, open and close the details of its tool
  lines, resize its window and zoom it; a short session ending on a long answer goes through the same. Both
  also open in the window of a large display (`ChatHarness.wideWindow`), where the conversation
  runs the whole width of the card, to resize it, and the long one to scroll and stream. The harness counts the work of the main thread in each frame, idle
  time included: a frame over 8.3 ms, the budget of a 120 Hz display, is a hitch.
- They are XCTest, for its metrics (clock, CPU, signposts), and built in release: a debug build
  skips the measurements. `make perf-swift` runs them all and prints a `PERF` line per scenario;
  `make perf-swift PERF_FILTER=testStreamIntoLongSession` runs one.
- `make perf-swift-budget` runs the few that hold the chat to its budgets: `ChatBudgetTests` fail
  past them, about three times what an Apple silicon Mac measures (a scroll of the long session
  keeps its 95th percentile under the 8.3 ms of a frame, its rows drawn, and so does a resize of
  its window as wide as a large display; the opening and the scroll of one whose messages carry the
  thumbnails of images keep the budgets of the long session), `GroupBudgetTests` the chats of a group
  side by side (two and three conversations of 2,000 items whose agents all write at once, and a
  scroll of one of them while the two others write, each frame within the 8.3 ms of a frame),
  `ChatScaleTests` the
  sessions of 20,000 and 76,000 items (their memory, an item that comes, a scroll, an answer
  streaming, a zoom), `ChatToolsScaleTests` the frame that hides the work of the agent in those
  sessions and shows it again, `PeerMessageScaleTests` the naming of the recipients of the messages between agents
  in those sessions (a lookup per message left unnamed, never a walk over every row),
  `ChatBottomTests` a scroll that reaches the bottom (no frame moves the conversation
  past what the gesture asks while rows land or the agent writes, and the bottom is followed
  again once it ends),
  `TranscriptListTests` check what the conversation holds and where it scrolls: no row
  in view left undrawn, no jump as rows come above the reader, the bottom followed while the agent
  writes, the reader kept on their row through a zoom, `TranscriptToolsToggleTests` the reader
  kept on what they read as the setting hides the tools and the edits and shows them again, and
  `ComposerInputTests` how the text of the
  composer grows, scrolls and takes its keys and pastes, and that its "@" list opens over the
  conversation without moving it (those run in debug too). `ChatRowsParityTests` runs there with all
  its seeds: a debug build runs a few, its slow rows holding the main actor from the other tests. A
  measure prints its median, 95th and 99th percentiles, worst frame and share of hitches. A budget
  a busy Mac exceeds, as a scroll or a fling through a large session, takes the best of three runs:
  a busy machine slows one, a regression all three.
- `TranscriptInvariantTests` open conversations of every shape, an empty one, a short one, one
  compacted, a long one paged in, and live them as the app does: a message sent, pending then
  taken, the agent answering with a command running then done and a long text, the older pages,
  a resize, a zoom, a message waiting in the queue then taken, a jump to rows far from the view,
  as to an anchor. After each step, once the
  conversation rests, `ChatHarness.invariantProblems` must find nothing: every row of the model in
  the document, in order, laid out at the size of the conversation and placed at the height of its
  layout right under the row above, the document as tall as its rows, each canvas drawing the
  layout of its own row within its frame, each band of a row in view showing an image of that
  layout and, as Core Animation renders the window, nothing below the row, each view of its own
  as high as SwiftUI lays it out, no
  canvas showing for no row, every message of the user
  once, pending, waiting or taken, a conversation shorter than its view at its top, and no failed
  load. `TranscriptUnfoldTests` hold to the same what the reader opens and closes in the rows: the
  detail of a command and all of its output, a block of code, a file and all its lines, a pasted
  text, a compaction, the prompt of a sub-agent, a long block of tool lines, as it is and as it
  grows past four lines; `TranscriptDetailTests` where the view stands as a
  detail opens at the bottom, high in the view or up in the conversation. They run in debug with
  the others, `TranscriptToolsToggleTests` too, and in release with `make test-chat-release`,
  `make test-swift-release` and `make perf-swift-budget`.
- The window of the harness is borderless and lies off every screen: a test never shows a window
  nor takes the focus. Every window of a harness is an `OffscreenWindow` (`FeatureTesting`), which
  stands a hundred thousand points below and left of all the screens and keeps that origin whatever
  moves it: AppKit puts back on a screen a window it orders in, or every window as the screens
  change, and SwiftUI sizes the window of its content. A chat harness fails its test, the window
  ordered out, should its window ever stand on a screen.
- A test never waits without a bound, for it may hang a run past its end, its window left open: a
  wait spins with a hang guard, a loop counts its frames, and the window of a chat harness never
  waits for the queue of the app, which nothing fills in a test, for an event a view asks while it
  follows a press (`HarnessWindow`). After a run, no `xctest` process of it is left
  (`pgrep -fl xctest`).
- The work behind a frame carries signposts of the subsystem `com.hubloo.app`, which Instruments
  shows next to the hitches of the app: `BuildTranscript`, `RenderMarkdown`, `ParseDiff` (category
  `chat`), `ApplyLiveText` (`store`), `Highlight` (`rendering`).

## Performance of the lists

- `SidebarPerformanceTests` (`swift/Features`) show the sidebar of a heavy user
  (`SyntheticSidebar`, in `FeatureTesting`): 300, 1,000 and 3,000 sessions listed among 8,849,
  the others archived imports, over three machines and many folders, ten groups of three chats
  among them. They scroll En cours,
  Récents and Dossiers top to bottom, Récents and En cours again while a session changes every
  100 ms, En cours with twenty sessions working, type in the search, and scroll its hits.
  `make perf-swift PERF_FILTER=SidebarPerformanceTests` prints a `PERF` line per scenario and size.
- `SidebarBudgetTests`, run by `make perf-swift-budget`, hold the 3,000 sessions to their budgets.
- Their window is never ordered in: nothing shows. In the scenarios where twenty sessions work,
  their spinners turn by Core Animation, as in the app.
- The work of the sidebar carries the signpost `BuildSidebar` (category `sidebar`).

## Performance of the window

- `WindowPerformanceTests` (`swift/Features`) show the main window of a heavy user, the sidebar,
  the chat and the inspector of one session among 9,000 held (`SyntheticSidebar`, 300 listed, the
  others archived imports), while twenty agents work: each streams about thirty deltas of text a
  second, finishes an item every second and a half, tells its activity every second, changes its
  session every three seconds and its git state every five, through the stream of its machine
  (`ScriptedStreamTransport`, the frames encoded before the measure). They measure the work of the
  main thread per second, at rest, with the agents in the background and with the session open
  among them, and count the bodies of the window, the sidebar, the inspector and the composer
  evaluated per second (`BodyCount`, in `FeatureCore`, which counts nothing until a test turns it
  on), and what the frame of a zoom costs the whole window. `make perf-swift PERF_FILTER=WindowPerformanceTests` prints a `PERF` line per scenario.
- `WindowBudgetTests`, run by `make perf-swift-budget`, fail when an agent in the background draws
  any of those views, when the session open draws them more than its changes ask, or when the work
  of the main thread passes about three times what an Apple silicon Mac measures.
- The window of the harness is borderless, lies off every screen and is never ordered in. A
  harness whose machines do not all connect, or whose store applies nothing of what streams,
  fails rather than measure a window with nothing to draw.
- A batch of updates applied by the store carries the signpost `ApplyBatch` (category `store`).

## The slides of the sidebar

- `SidebarPagesTests` and `SidebarRealPagesTests` (`swift/Features`) hold the slide between two
  views of the sidebar halfway and read the frame drawn off screen. The macOS runners of CI draw a
  view coming in where its transition ends, so the suites first check, with a move of SwiftUI
  itself, that the Mac draws one halfway, and are skipped where it does not ("needs a Mac that
  draws moves off screen"): they run only on a development Mac. A change to the sidebar, its pager
  or its views passes a local `make test-swift` before it is pushed; CI does not check its slides.
