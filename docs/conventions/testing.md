# Testing

- Every change comes with its tests. Go and the runner keep 90 % of statements covered
  (`make test-go`, `make test-runner`); the entry points and generated code are left out.
- Go: testify, the race detector, `t.Context()`, temporary directories (`t.TempDir()`, or
  `os.MkdirTemp("/tmp", …)` when a Unix socket needs a short path).
- A test that measures speed is built without the race detector (`//go:build !race`), which slows
  SQLite down tens of times; `scripts/coverage.sh` runs it apart, by its name.
- Each interface has a contract suite that every implementation runs: a package
  `internal/<domain>/<domain>test` next to the interface (`internal/session/sessiontest`) whose
  `Run` takes a constructor.
- Left out of the coverage, since the tests of the implementations run them, and listed one by one
  in `scripts/coverage.sh`: the contract suites `keystoretest`, `usertest`, `sessiontest`,
  `itemtest`, `eventtest`, `storetest`, `projecttest`, `commandtest`, `menutest`, `connectortest`,
  `historytest`, `importertest`, `inspectortest`, `workspacetest`, `searchtest`, `identitytest` and `executortest`
  (under `internal/<domain>/`), and the database of the SQLite tests,
  `internal/database/sqlite/sqlitetest`. A new suite is added to both lists; any other test helper
  counts.
- `internal/e2e` runs the whole service end to end, as `make test-go` does with every package: the
  real modules, a SQLite database in a temporary data directory and the real Unix socket, with the
  test binary standing in for `hubloo-runner`, `claude` and the login shell of the user, as the
  tests of `internal/runner` do. It
  drives a session through the API and the stream as the app does, and restarts the service on the
  same data. It never calls a model nor the network, and stays within a few seconds under the race
  detector.
- Swift: Swift Testing, in the packages of `swift/` (`DesignSystem`, `Kit`, `Features`) and of
  `apps/mac/` (`ServiceSetup`, `Notifications`), every one listed in `SWIFT_PACKAGES`
  (`make test-swift`). What touches macOS sits behind a protocol the tests replace with a fake:
  `ServiceInstaller` for launchd, `NotificationCenterClient` for the notification center.
- The tests of Kit run in release as well (`make test-kit-release`, the job `kit (release)` of
  CI): the app is built with the optimizer, which changes how some concurrent code behaves.
  `make test-swift-release` runs them with the invariants of the conversation built in release
  (`make test-chat-release`, below), which a change to the chat passes before it is pushed: CI
  runs those in debug alone, a release build of Features taking its job past its time.
- A Swift test never bounds by a short time what a busy machine delays: CI tests every package side
  by side on a few cores, where a test may wait seconds for the main actor. It awaits a signal of
  the work it waits for, as the drawings of the bands of a row (`BandRenderer.drawingsLanded`), or
  reads its condition with `eventually`, whose bound of thirty seconds only guards against a hang;
  a sleep before an assertion, or a deadline of a few seconds, fails there. A test shares nothing
  the tests beside it write, which run in parallel in any order: the images of the rows, decoded
  once for the process, are kept by the item they belong to, so each test names its own items.
  SwiftUI edits the text fields of all its windows with one field editor, which a field taking the
  focus takes from any other window: the tests that put the caret in a field of SwiftUI run one at
  a time (`.serialized`, as `FocusTests.Search`).
- The Swift tests read the English of the code, but for the packages of `SWIFT_BUILD_PACKAGES`,
  built by Swift Build so their catalogs are compiled: their tests ask for each language with an
  explicit locale, never the locale of the Mac they run on (swift-style.md, Strings and languages).
- Scripts: a script whose mistakes no test could undo, as the publication of a release, has a test
  next to it, `scripts/<name>_test.sh`, that runs it in a temporary repository against fakes of the
  tools it drives, put first on the `PATH`: never the network, a keychain, a signature or a
  notarization (`make test-scripts`).
- Before pushing: `make lint` and `make test`.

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
  streaming, a zoom), `PeerMessageScaleTests` the naming of the recipients of the messages between agents
  in those sessions (a lookup per message left unnamed, never a walk over every row),
  `ChatBottomTests` a scroll that reaches the bottom (no frame moves the conversation
  past what the gesture asks while rows land or the agent writes, and the bottom is followed
  again once it ends),
  `TranscriptListTests` check what the conversation holds and where it scrolls: no row
  in view left undrawn, no jump as rows come above the reader, the bottom followed while the agent
  writes, the reader kept on their row through a zoom, and `ComposerInputTests` how the text of the composer grows, scrolls and takes its keys
  and pastes (those run in debug too). `ChatRowsParityTests` runs there with all its seeds: a debug
  build runs a few, its slow rows holding the main actor from the other tests. A measure prints its
  median, 95th and 99th percentiles, worst frame and share of hitches. A budget a busy Mac
  exceeds, as a scroll or a fling through a large session, takes the best of three runs: a busy
  machine slows one, a regression all three.
- `TranscriptInvariantTests` open conversations of every shape, an empty one, a short one, one
  compacted, a long one paged in, and live them as the app does: a message sent, pending then
  taken, the agent answering with a command running then done and a long text, the older pages,
  a resize, a zoom, a message waiting in the queue then taken. After each step, once the
  conversation rests, `ChatHarness.invariantProblems` must find nothing: every row of the model in
  the document, in order, laid out at the size of the conversation and placed at the height of its
  layout right under the row above, the document as tall as its rows, each canvas drawing the
  layout of its own row within its frame, no canvas showing for no row, every message of the user
  once, pending, waiting or taken, a conversation shorter than its view at its top, and no failed
  load. They run in debug with the others, and in release with `make test-chat-release`,
  `make test-swift-release` and `make perf-swift-budget`.
- The window of the harness is borderless and lies off every screen: a test never shows a window
  nor takes the focus.
- The work behind a frame carries signposts of the subsystem `com.hubloo.app`, which Instruments
  shows next to the hitches of the app: `BuildTranscript`, `RenderMarkdown`, `ParseDiff` (category
  `chat`), `ApplyLiveText` (`store`), `Highlight` (`rendering`).

## Performance of the lists

- `SidebarPerformanceTests` (`swift/Features`) show the sidebar of a heavy user
  (`SyntheticSidebar`, in `FeatureTesting`): 300, 1,000 and 3,000 sessions listed among 8,849,
  the others archived imports, over three machines and many projects, ten groups of three chats
  among them. They scroll En cours,
  Récents and Projets top to bottom, Récents and En cours again while a session changes every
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
