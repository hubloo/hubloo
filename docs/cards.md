# Cards

A card is a block of native content the agent shows in the conversation, or a question it asks the
user through one. The agent reaches cards through tools of the hubloo MCP server (`show_timeline`,
`ask_choice`, …); the service checks what it sends, stores a card as an item, and the app draws
it. Eighteen elements build on one base. This document is the manual of both: what a card does from
the call of its tool to its end, what an element may and may not touch, and the rules every element
follows.

## Vocabulary

| Term     | Meaning                                                                                        |
| -------- | ---------------------------------------------------------------------------------------------- |
| Card     | a block of native content the agent shows; one item of the conversation                        |
| Kind     | one kind of card: its tool, its input, how the input becomes a card (`card.Kind`)              |
| Element  | the work that adds one kind: its proto, its Go package, its Swift layout, its fixture          |
| Show     | a kind whose tool returns at once ("The card is shown.")                                       |
| Ask      | a kind whose tool waits for the answer of the user (`card.Asking`)                             |
| Answer   | what the user gave an asking card: in the card, or in words from the composer                  |
| Decline  | the user refusing to answer an asking card, with an optional reason; never a negative answer   |
| Action   | a button of a card whose click sends the agent a message (`CardAction`)                        |
| Asset    | a file a card refers to (image, video, PDF, font), copied when shown, served by the service    |
| Key      | an optional name the agent gives a card; showing a card with the same key replaces it in place |
| Fallback | the plain text a card reads as where its body cannot be drawn                                  |
| Site     | what a kind may read of the worksite of the session (`card.Site`): files, assets, changes      |
| Draft    | the card a kind builds (`card.Draft`), before the base gives it its id, state and version      |

## The life of a card

### Show

The agent calls the tool of a kind. `card.AsTool` decodes the input (an unknown field is refused),
opens the site of the session, has the kind build its draft, checks the draft is a card (exactly
one body, at most `card.MaxCardBytes` encoded), then `Cards.Show` stores it as an item, journaled
with its event, and indexes it in the table `cards`. The agent reads "The card is shown.".

A card shown with a key replaces the card of the same key in the session: its item keeps its id and
position, only its content changes. A key whose card a rewind withdrew shows again after what came
since, never in its old place. Without a key, every call makes a new card. A card that asks takes
no key: a later card would replace it while the agent waits.

### Ask and wait

An asking kind's tool declares `waits_for_user`: the runner gives its call no timeout, and the
translator shows the session at work on a tool rather than stalled. `Cards.Ask` opens the wait,
stores the card `WAITING` and sets the session `WAITING`, then blocks until the card ends. The
session stays `WAITING` while any card of it waits, whatever its agent reports, as with a pending
permission. Before it releases the call, every answer given in the card passes the `Reply` of the
kind as a check: one it refuses is refused to the user and the card keeps waiting.

How a card that asks ends, and what the agent reads:

| End       | What ends it                                                                                                        | The agent reads                                                   |
| --------- | ------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| ANSWERED  | an answer in the card (`AnswerCard`), or a message that names it (below)                                            | the text of `Reply`, or "The user answered in their own words: …" |
| DECLINED  | a decline (`AnswerCard` with `decline`), its reason in `answer.comment`                                             | "The user declined." or "The user declined: …"                    |
| CANCELLED | the call ends (end of the turn, the runner's `ToolCancelled`), Esc, send now, a rewind, the deletion of the session | "The question was cancelled."                                     |
| LOST      | the service stopped or crashed while it waited, or a fork copied it waiting                                         | nothing: no call waits any more                                   |

An answer or a decline sets the session back to `WORKING` once no card of it waits: the agent goes
on with its turn. A cancel leaves the state of the session to the run, which ends the turn.

### Answer in the card

The app sends `POST /v1/sessions/{session_id}/cards/{card_id}/answer` with a `CardAnswer` whose case
is the kind's (`choice`, `form`, `annotation`). The answer is required unless the card is declined,
and an answer in words (`text`) is refused there: only a message answers in words.

### Decline

Every asking card can be declined, and a refusal is always a decline: "Cancel" of `ask_form` and
`annotate_image` and dismissing `ask_choice` decline at once; "Refuse…", the decline of an asking
card whose element names none, asks the user for an optional reason. The chrome draws the decline
button, and its label is the app's. So ANSWERED always means the user went along, and the folded
line colours follow.

### Answer in the composer

While cards wait the composer stays usable. When the user presses Return, the app names in
`SendMessageRequest.answers_card_ids` the cards the chat showed waiting at that moment: the `.card`
rows of `ChatModel.rows` in the waiting state, never the cards the rows builder keeps, which hold
those a rewind took out. The service answers those that still wait with `CardAnswer.text` = the
message. The message then shows as the user's bubble and is given to no agent: the tools of the
cards return it.

A message answers only cards the user saw. One that names none, because it was sent before the card
reached the app, or whose cards all ended meanwhile, goes to the agent like any message, queued
behind its cards. **A message with images never answers a card**: it goes to the agent, queued
behind the cards, or cancels them first when it is sent now.

### Actions

A `CardAction` is a button whose click (`POST /v1/sessions/{session_id}/cards/{card_id}/actions/{action_id}`)
sends the agent a message, queued like a message of the user: its item is a `UserMessage` with
`card_action` set, which the app draws as one grey line ("Pause · PostgreSQL migration") in its own
language, while the agent reads an English sentence ("The user clicked “Pause” on the card
“PostgreSQL migration”."). The card itself is unchanged. A click while a card waits is queued
behind it and answers nothing. Opening an app, a file or a URL is local to the app (`open`) and
never reaches the service.

### Esc, send now, rewind, delete

Esc (`InterruptSession`), a queued message sent now (`SendMessageNow`), a message sent now with
images, a rewind and the deletion of the session cancel the cards that wait first: the CLI is not
known to abort a pending MCP call, so the service never relies on it. A rewind withdraws card items
like any item.

### Restart, crash and fork

Nothing survives a restart, by design. A graceful stop leaves the waiting cards `WAITING`; the next
start marks them `LOST` and gives the agent the messages queued behind them. A crash leaves the
same, found at the next start. A crash of the runner alone ends the card `CANCELLED` and resumes
the agent. A fork copies the cards before its point with their ids and assets; a card waiting there
is copied `LOST`.

### Error codes

| Code               | HTTP | When                                                                                                                |
| ------------------ | ---- | ------------------------------------------------------------------------------------------------------------------- |
| `CARD_NOT_WAITING` | 409  | an answer or a decline for a card nothing waits for: it ended, the service restarted, or it never asked             |
| `INVALID_ANSWER`   | 400  | an answer the kind refuses, a missing one, or one in words; the card keeps waiting. The message is a fixed sentence |
| `CARD_NOT_FOUND`   | 404  | an action of a card or a button the session does not hold; an asset of another user or session                      |
| `INVALID_ARGUMENT` | 400  | the comment of an answer past 4 MiB                                                                                 |

The agent sees the errors of its input, and only those: an input a kind refuses, a path outside the
worksite (`OUTSIDE_SITE`), a file too large (`ASSET_TOO_LARGE`), a media type the app does not draw
(`UNSUPPORTED_MEDIA`) and a card past its size all wrap `agenttools.ErrInvalidInput`, whose text the
agent reads to fix its call. Any other failure reads "the tool failed".

## Assets, reads and limits

| Limit                      | Value                                 | Where                       |
| -------------------------- | ------------------------------------- | --------------------------- |
| One asset                  | 25 MiB                                | `card.MaxAssetBytes`        |
| The assets of a session    | 250 MiB                               | `card.MaxSessionAssetBytes` |
| One `Site.Read`            | 1 MiB                                 | `card.MaxReadBytes`         |
| One card, encoded          | 1 MiB, its assets apart               | `card.MaxCardBytes`         |
| The changes of `Site.Diff` | 500 files, then `Truncated`           | `workspace.MaxChangedFiles` |
| A tool that shows          | 60 s before the runner fails the call | `apps/runner/src/tools.ts`  |

- **Read and Asset limits.** The `limit` of `Site.Read` and `Site.Asset` caps the size of the file:
  zero or less means the cap of the base, and a positive limit lowers it, never raises it. A larger
  file fails with `ASSET_TOO_LARGE`.
- **The size of a card.** A card is one item, sent whole in one frame of the stream at every replay
  and laid out whole in the conversation, so the base refuses one heavier than `MaxCardBytes`, with
  an input error that names sizes alone. An element caps what it embeds (rows, hunks, snippets) so
  that its card stays well under it, and says what it left out.
- **Asset types.** PNG, JPEG, HEIC, GIF, WebP, SVG, PDF, MP4, QuickTime, TTF, OTF and WOFF2; any
  other is `UNSUPPORTED_MEDIA`. The type is sniffed from the bytes; HEIC, QuickTime and SVG, which
  the sniffing cannot tell, need their extension and bytes that prove it. A HEIC or a QuickTime
  file opens with an `ftyp` box whose major or a compatible brand is of its type (`heic` and the
  other HEVC brands for HEIC, never `mif1` alone, which AVIF carries too; `qt  ` for QuickTime). An
  SVG is sniffed strictly: a well-formed XML document whose root is `svg` (a leading HTML comment or
  DTD entities are refused).
- **Sizes in pixels.** `CardAsset.width` and `height` are set for PNG, JPEG, GIF and WebP only: they
  are zero for HEIC, SVG and videos, which an element sizes otherwise. They are the size of the
  image as it shows, its EXIF orientation applied (`card.ImageSize`, which reads the headers
  alone): a photo whose orientation, 5 to 8, turns it a quarter has the width and the height of
  its stored pixels swapped, as the app draws it.
- **Snapshots.** `Site.Asset` copies the file when the card is shown: the agent may change or delete
  it afterwards. `Site.Read` content is embedded in the body, not an asset. Assets are stored once
  per distinct content of a user (`card_blobs`) and once per use in a session (`card_assets`); a
  fork copies the rows, never the bytes; the purge removes them with their last session
  (persistence.md).
- **What counts against the session.** An asset counts from the call of `Site.Asset`, which copies
  the file anew at every call. A call that shows no card leaves none: `card.AsTool` records the
  assets the site copies during the call, and when its kind refuses the input, its draft fails the
  checks of the base or the show fails, `Cards.Discard` deletes them, with their bytes once no
  asset of the user holds them. So a kind calls `Site.Asset` whenever it needs to, before the checks
  that read the asset (its media type, its size) or after. A card shown keeps its assets, as does a
  card that asked once shown, even when its end could not be stored. A keyed card replaced with new
  assets keeps the old ones counted, so a card refreshed often shows few or small images.
- **The route.** `GET /v1/sessions/{session_id}/assets/{asset_id}` is a plain `net/http` handler
  (`internal/api/assets.go`), outside the proto service: it has no RPC and no entry in
  `docs/api/openapi.yaml`. It serves the bytes to the owner of the session only (`CARD_NOT_FOUND`
  otherwise), under their media type, with `X-Content-Type-Options: nosniff`,
  `Content-Security-Policy: default-src 'none'; sandbox` and an immutable cache of a year: an id
  names its bytes for good. It serves the assets of a deleted session to its owner until the purge.
- **The app.** `AssetStore` (Kit) fetches an asset through the transport of the machine, the Unix
  socket or the network alike, and keeps it sealed in the Caches of the app. An element reads the
  assets ready so far from its `CardContext`; the row is laid out again as each arrives.
- **What `Site.Diff` compares.** The worksite against the default branch of its origin: the commits
  since the merge base, plus uncommitted and untracked changes; against `HEAD` without an origin.
  The paths are relative to the worksite; a worksite deep in its repository gives the changes under
  it alone, while each unified diff names its files from the root of the repository, as git writes
  them. Past 500 files, `Changes.Truncated` says the list is cut (the tracked files come first),
  and a card that shows or counts the changes says so.
- **The 60 seconds of a tool that shows.** The runner fails a call that does not return within 60 s
  (a tool that asks has no timer). A kind that reads git or many files bounds its work, as
  `show_diff` and `complete_session` must: the agent would be told the tool failed while the card
  still shows, and a retry would show it twice.

## The elements

| Element      | Tool               | Kind | Rendering       | Assets            | Proto file                 | Go package    |
| ------------ | ------------------ | ---- | --------------- | ----------------- | -------------------------- | ------------- |
| timeline     | `show_timeline`    | show | drawn           | none              | `cards/timeline.proto`     | `timeline`    |
| image        | `show_image`       | show | drawn           | images            | `cards/image.proto`        | `image`       |
| metrics      | `show_metrics`     | show | drawn           | none              | `cards/metrics.proto`      | `metrics`     |
| open         | `open`             | show | drawn           | none              | `cards/open.proto`         | `open`        |
| choice       | `ask_choice`       | ask  | drawn           | optional previews | `cards/choice.proto`       | `choice`      |
| table        | `show_table`       | show | drawn           | none              | `cards/table.proto`        | `table`       |
| compare      | `compare_images`   | show | drawn           | 2 images          | `cards/compare.proto`      | `compare`     |
| diff         | `show_diff`        | show | drawn           | none              | `cards/diff.proto`         | `diff`        |
| code_tour    | `code_tour`        | show | drawn           | none              | `cards/code_tour.proto`    | `codetour`    |
| view         | `show_view`        | show | drawn or hosted | none              | `cards/view_card.proto`    | `view`        |
| summary      | `complete_session` | show | drawn           | images            | `cards/summary.proto`      | `summary`     |
| chart        | `show_chart`       | show | drawn           | none              | `cards/chart.proto`        | `chart`       |
| diagram      | `show_diagram`     | show | its PR decides  | none              | `cards/diagram.proto`      | `diagram`     |
| form         | `ask_form`         | ask  | hosted          | none              | `cards/form.proto`         | `form`        |
| recording    | `show_recording`   | show | hosted          | video             | `cards/recording.proto`    | `recording`   |
| file_preview | `preview_file`     | show | drawn thumbnail | PDF, fonts        | `cards/file_preview.proto` | `filepreview` |
| annotation   | `annotate_image`   | ask  | hosted          | image             | `cards/annotation.proto`   | `annotation`  |
| deck         | `present`          | show | drawn           | images            | `cards/deck.proto`         | `deck`        |

"Drawn" is laid out in `RowLayout`s; "hosted" is a SwiftUI or AppKit view in the slot of the card,
behind a drawn poster until the reader activates it. The proto files are under
`proto/hubloo/v1/`, the Go packages under `internal/card/`. The Swift name of an element is its name
in CamelCase (`CodeTour`, `FilePreview`); its fixture keeps the name of the table
(`code_tour.json`).

No card asks the user whether the agent may act: the permission mode of the session settles that,
and a card that asked would stop a session the user runs without permission prompts. The prompt
and the description of `ask_choice` tell the agent so. The cards of `request_approval`, which older
sessions hold and an older service still asks, keep their body (`ApprovalCard` in
`cards/approval.proto`, `card.Body.Approval`), and the app still draws and answers them
(`CardRows+Approval.swift`, `Transcript/Cards/Approval.swift`); no tool of this service shows one.

What each element must know:

- **timeline** and **choice** are the references, one that shows and one that asks: copy their
  structure file for file. A timeline draws the links of its events through the safe-link check.
- **image**: one image or a gallery of up to 12, 50 MB together; a click shows them in Quick Look
  (`context.quickLook(ids, selected:)`). It takes the images `RowImages` decodes, PNG, JPEG, GIF,
  WebP and HEIC, and refuses an SVG, which the agent renders to a PNG first.
- **metrics**: 2 to 6 tiles. The tone of a delta comes from `better: higher` or `lower`, and a delta
  always carries an arrow and a sign.
- **open**: chips that open a file, a folder, a terminal or a page on the Mac. Paths are relative to
  `context.folder`, the folder the agent works in: its worksite while the session holds one it has
  not let go, else the folder the user chose, as the service resolves them.
  `context.worksiteFile(path)` resolves a path and refuses one that leaves the folder, even through
  a symbolic link;
  `context.openFile(path)` opens it through `SafeFile`, which shows a program, a script or an
  installer in the Finder instead, and the chip then says "Show in Finder". A Finder target on a
  file selects it in its folder (`context.revealFile(path)`), and a terminal opens through
  `context.openTerminal(path)`, which refuses a link. It is off for a remote machine (`isLocal`),
  and asks `context.confirm(_:)` before it opens a URL that is not local.
- **choice**: 2 to 4 options, `recommended`, `multiple` and `allow_other`; the keys 1 to 4 and
  Return reach `performChoice` as `CardKey.digit(n)` and `CardKey.return` while the card holds the
  keys (Writing the Swift side). Dismissing it declines. Its options are answers, never approvals.
- **table**: the sort is state of the chat; 8 rows, then a fold; copy as CSV or as Markdown. A
  monospaced column (paths, routes, ids) is cut in the middle, so its end shows; other text is cut
  at its end.
- **compare**: side by side, with a slider or an overlay that may be hosted. `Build` checks that the
  two images have the same size, which `CardAsset` gives for PNG, JPEG, GIF and WebP only.
- **diff**: the hunks come from `Site.Diff`, never from the text of the agent; notes per hunk. It
  says when `Changes.Truncated` cut the list, caps the hunks it embeds to stay under the size of a
  card, and returns within the 60 s of a tool that shows.
- **code_tour**: the snippets are read at show time with `Site.Read`, with their lines; the step is
  state of the chat.
- **view**: wraps the existing `View` of the catalogue; its buttons are card actions. Its proto file
  is `cards/view_card.proto`, since `view.proto` exists, and the card reads like the views of the
  modules (swift-style.md).
- **summary**: `complete_session` already exists as a builtin tool, and the registry refuses a
  second tool of the same name. So the summary element is the one exception to the files an
  element owns: it enriches `complete_session` in `internal/agenttools/builtin/builtin.go` (and its
  tests) with optional fields and the summary card, and registers no tool of its own; its package
  `internal/card/summary` holds what builds the body. The call that exists today keeps working, the
  changes are counted from `Site.Diff` (saying when they are truncated), and its work stays within
  the 60 s of a tool that shows.
- **chart**: line or bar, up to 4 series, one axis, a fixed order of colours checked for colour
  blindness; hover is hits. A drawn chart strokes with `.stroke(RowPath(path), …)`, since `CGPath`
  is not `Sendable`.
- **diagram**: the hardest element; its agent writes its approach in the pull request before
  building. It may draw a native subset of a language, or render a bundled one to an image.
- **form**: up to 5 fields (text, choice, toggle, number), defaults and an error per field. A
  required field says "Required" in grey from the start, its red error coming after an edit.
  "Cancel" declines at once; the button that submits reads a fixed "Send", and Return sends as it
  does once it is enabled.
- **recording**: an AVPlayerView in a slot, playing `await context.file(assetID)`, the poster frame
  drawn, ending with a command that marks it done; chapters. A video asset has no size in pixels:
  the element reads it from the bytes in the app.
- **file_preview**: a thumbnail made in the app, Quick Look on a click (`context.quickLook`). The page
  of a PDF is drawn off the main thread, as an image decodes: a layout on the main thread shows the
  loading box until it is drawn. It refuses an SVG, as image does: the agent renders it to a PDF or
  a PNG first.
- **annotation**: the answer carries the marks (box, arrow, pen, text) in pixels of the image as it
  shows, within the size its asset gives, and the notes, and the agent reads them as text from
  `Reply`. The base gives no write into the worksite, so the annotated image is not written there
  in this release.
- **deck**: one slide in the thread and the deck full screen in a window of its own; slides in
  Markdown with a few layouts, speaker notes. The card and the window hold the images of the slide
  shown and of its neighbours alone, the window at the size of its screen.

What applies to more than one element:

- Every element that asks reuses the pattern of `ask_choice`: `card.Asking`, the `Reply` check, the
  short answer of the collapsed line, and the footer the chrome owns. The element hands
  `ConversationLayouts.card` its state, its own `buttons` and the agent's `actions` once; a card
  that waits says how it is declined in its state, `.waiting(decline:)`, with `.refuse(locale:)`
  (asks why), `.cancel(locale:)` (a form) or `.dismiss(locale:)` (a choice), and the chrome draws
  that decline first, the actions, then the buttons. A card that shows never has a decline.
- A button that cannot run yet ("Send" before anything is chosen) is a `CardFooterButton` with
  `isEnabled: false`, and an icon of the header that cannot act where the card stands (the arrow to
  the step before, on the first step) a `CardHeaderButton` with `isEnabled: false`: each keeps its
  place, drawn fainter, and takes no click; VoiceOver still reads it in its place, dimmed
  (`RowLayout.disabledButtons`). While an answer or an action of the card is on its way, the chat
  passes `isSending: true`: the footer turns disabled and a small spinner shows.
- A body that cuts its content (8 rows of a table, a long hunk, a long snippet) draws
  `CardBody.fold` under it, never a fold of its own; a body that offers buttons (the chips of
  `open`, the options of `ask_choice`) draws `CardBody.buttons`, the look of the footer.

## Adding an element

### The files an element owns

An element changes only these files, where `<element>` is its name in the table, `<package>` its Go
package and `<Element>` its Swift name:

- `proto/hubloo/v1/cards/<element>.proto` (`view_card.proto` for view);
- `internal/card/<package>/`, its tests included;
- `swift/DesignSystem/Sources/DesignSystem/Transcript/Cards/<Element>.swift` (and more files named
  `<Element>+<Part>.swift` or `<Element>…swift` there when it needs them, to keep each file within
  the length the lint allows; `MetricsCard.swift` for metrics, as the target has a `Metrics.swift`);
- `swift/DesignSystem/Sources/DesignSystem/Card<Element>.xcstrings`;
- `swift/DesignSystem/Sources/DesignSystem/Gallery/Cards/GalleryCard<Element>.swift`;
- `swift/DesignSystem/Tests/DesignSystemTests/Card<Element>Tests.swift`;
- `swift/Features/Sources/Chat/Cards/CardRows+<Element>.swift`;
- `swift/Features/Tests/ChatTests/CardRowsTests+<Element>.swift`;
- `swift/Features/Tests/ChatTests/Cards/<element>.json`, and its assets next to it
  (`<element>.<asset-name>`);
- the code `colony run generate` writes from its proto file.

Two shared lines may change with it: a symbol its body needs, added to `Symbol`
(`swift/DesignSystem/Sources/DesignSystem/Support/Symbols.swift`; the header symbol of every element
is already there), and nothing else. The summary element also owns `complete_session` (above).

Every other file is the base's: the chrome, `CardBody`, `CardContext`, the dispatch of `CardRows`,
the plumbing of the service, `internal/card` itself, `kindtest`, the prompt, `app.go`. An element
that needs one changed (a new `DrawItem`, a chrome option, a field of `CardContext`) stops and says
so rather than changing it.

### Generated code on a rebase

The generated files are shared: `docs/api/openapi.yaml` is one file for every proto, and so are the
descriptors and the mocks. On a rebase conflict in generated code (`internal/gen/`,
`swift/Kit/Sources/Kit/gen/`, `apps/runner/src/gen/`, `docs/api/openapi.yaml`, `**/mocks/`), take
the base's version and run `colony run generate` again, then commit the result in the generated
commit of the element. Never merge generated code by hand.

### `app.go` is already wired

`internal/app/app.go` already lists the Fx module of every element, as an empty
`fx.Module("card-<element>")` in its package. An element adds its tool in its own `module.go` or
main file, `fx.Module("card-<element>", fx.Provide(agenttools.AsTool(New)))`, and never edits
`app.go`.

### The checklist

1. `proto/hubloo/v1/cards/<element>.proto`: the fields of its body (and of its answer, for a kind
   that asks), documented; additive changes only. `colony run generate`, its output in its own
   `chore(proto): …` commit.
2. `internal/card/<package>/`: an input struct with JSON tags and its schema; `Tool()`, whose
   description says when to use it and contains the word "card"; `Build`, which checks the input
   with `card.Required`, `card.Invalid` and `card.Link`, applies its limits and reads through the
   `Site` it is given; `Reply` for a kind that asks, with `var _ card.Asking[input] = kind{}`; its
   tests, `kindtest.Show` or `kindtest.Ask` first, then its own cases; its `Module`.
3. Swift DesignSystem: in `Transcript/Cards/<Element>.swift`, its content value type (Hashable,
   documented) and `ConversationLayouts.<element>Body(_:width:locale:)` laid out on the shared
   chrome; its strings in `Card<Element>.xcstrings`, English keys with French translations and
   plurals where counted, read with `LocalizedStringResource("…", table: "Card<Element>", bundle:
   #bundle).string(in: locale)`; its gallery entry `GalleryCard<Element>.swift`, which replaces the
   fallback; its tests (layout, hits, spoken text in English and French).
4. Swift Chat: `CardRows+<Element>.swift` maps the proto to its values and implements the seams it
   needs: its layout, and for some the view it hosts, the answer it sends and the commands it takes.
   What it keeps goes in `CardRowState.element`; the assets, the folder, `isLocal` and the senders
   of the answer and the decline come from `CardContext`. It never edits a shared file of the chat.
5. `<element>.json` with realistic content, and the screenshots of
   `colony run card-shots -- <element>` (light, dark, answered for a kind that asks, and active for
   one that hosts a view), read with the eye next to real rows before anyone else sees them.
6. `colony check` green.

### Writing the Go side

- Check every input with the helpers of `internal/card`, so all elements read the same:
  `card.Required(field, value, max)` trims, counts characters and wraps `ErrInvalidInput`;
  `card.Invalid(format, args…)` wraps `ErrInvalidInput`; `card.Link(label, url)` makes a `CardLink`
  from an http or https address with a host and no user information, and nothing else. The text of
  an input error is read by the agent, which fixes its call.
- A `Reply` error never quotes the answer: the API tells the app that the card refuses it, and
  nothing more. `Reply` is pure: it runs once as the check of an answer, against the card as
  drafted, and again for the text the agent reads, against the card as it ended; it reads only the
  body of the card and the answer.
- A card that asks sets no key.
- A tool depends only on a narrow adapter it needs, never on `importer` or `history` (Fx: the tools
  are built before the services they would drag in).
- Logs carry ids, kinds, sizes and states, never an input, a title, a body or an answer.
- `kindtest.FakeSite` behaves as the site of the service: a missing file is an input error, `Diff`
  takes the changes at or under its paths and says `Truncated`, an image asset it decodes has its
  size, and it holds the assets it copies (`FakeSite.Assets`) until the tool of a call that shows no
  card discards them. `kindtest.Show` and `kindtest.Ask` check that the card of the valid input
  holds assets the site holds, and that an invalid input leaves none.
- The service tells the agent about the cards in its system prompt
  (`internal/executor/claudecode/prompts/`), which has it search its tools with the query
  "+hubloo card" and 30 results; the description of a tool says when to use it, and that text is
  the job of the element.

### Writing the Swift side

An element is a file `CardRows+<Element>.swift` in the Chat target, and its layouts and views in
the design system. Every seam gets the card, its `CardRowState` and a `CardContext`; an element
never reaches into the chat nor edits it.

- `context.folder` and `context.isLocal`: the folder the agent works in (see open) and whether the
  machine is this Mac. `context.worksiteFile(path)` and `context.openFile(path)` resolve and open a
  path in it; `context.revealFile(path)` shows a file of it selected in the Finder, and
  `await context.openTerminal(path)` opens a window of Terminal at a folder of it. Each works on
  this Mac alone and refuses a path that leaves the folder, as written or through a symbolic link.
  They are the only way to the files of the folder: an element never calls NSWorkspace on a path
  of the worksite.
- `context.readingSize`: the reading size of the conversation, which the text follows. A drawn
  element lays its Markdown out at it; a hosted one sizes its slot from it, as its view grows with
  it. The row is laid out again when it changes.
- `context.assets`: the assets fetched so far. `assets.image(id, maxPixelSize:)` is nil on the main
  thread until the image is decoded: draw the placeholder; the chat decodes it off the main thread
  and lays the row out again. Ask for it at the size you draw it even before it is ready, so it is
  decoded as it arrives. An asset of `assets.failed` could not be fetched, and one of
  `assets.undecodable` came but its bytes decode to no image (above the limits of `RowImages`,
  truncated, or not the type declared): draw both as failed, never as to come. A hosted view reads
  `assets.data(id)`.
- `await context.file(id)`: the one copy of an asset in clear, for a viewer that reads only files,
  as a player. Never write a copy of your own. It goes as the chat closes.
- `await context.quickLook(ids, selected:)`: Quick Look over assets of the card; the chat holds the
  panel.
- `await context.perform(command)`: runs a command of the card, as a click on a hit would:
  `CardCommand.open`, or one of the element's own, which reaches `perform<Element>`. A hosted view
  writes what the reader did into `state.element` through a command its perform stores, so the
  footer's answer reads it; work that ends later ends with a command that marks it done, which lays
  the row out again.
- `await context.confirm(Confirmation(…))`: asks in the sheet of the chat and returns whether the
  user confirmed. Its words are the app's, never the agent's.
- `await context.answer(_:)` and `await context.decline(comment:)`: the one path of an answer.
- Keys: a click on a card, on its body or a control of its element, gives it the keys while the
  conversation has the focus. A digit reaches `perform<Element>` as `CardKey.digit(n)`
  (`card/key/<n>`), Return as `CardKey.return` (`card/key/return`); return false for a key you do
  not use. The keys leave the card as the composer takes the focus, the reader clicks elsewhere in
  the conversation, or the card's question settles.
- `perform<Element>` may await. What it changes in `state` after an await is merged, field by field
  and key by key of `state.element`, onto what the reader did meanwhile.
- `state.element` survives a card replaced under its key: clamp what it holds (a sort column, a
  slide, a step) to the card as it now is, and key a hosted view by its content (`.id`), so a player
  does not keep the old video.
- A string shown from the Chat file of an element comes from a function of the element in the
  design system, read in its `Card<Element>` table: the Chat target processes only its
  `Localizable.xcstrings`.
- Code blocks in the Markdown of a card do not fold, and their copy marks do not change.

## Versions of cards

`Card.component_version` is one version for the whole catalogue of cards (`card.ComponentVersion`
in Go, `CardRows.componentVersion` in Swift), and an app draws a card of a later version as its
title and fallback text. The first version of an element is version 1 and needs no bump: an older
app draws an unknown body as its fallback already. A bump is a change of the base, never of an
element: it would make every older app draw every card of every kind as its fallback, and two
elements bumping it would conflict (api-evolution.md).

## Security rules for elements

The agent writes what a card shows, and a card must not let it do more than show.

- **Links.** A link of a card is drawn through `CardBody.link`, which applies the safe-link check
  (`SafeLink.allows`, the one the text of a message passes): a web page or a mail address opens; a
  `javascript:` or `file:` address, or a web address naming a user before its host, is drawn as
  plain text. A view a card hosts opens links through `OpenURLAction.safeLinks`, which the chat
  installs. The Go side refuses the rest with `card.Link`. An element never opens an address of its
  own.
- **Buttons that answer.** Text the agent wrote never labels a button that answers a question: the
  words "Approve" or "Delete" would be the agent's to choose, and a button could say "Cancel" while
  it approves. The app owns the labels: the options of a choice are answers rather than approvals,
  and a form submits with a fixed "Send". A decline label is the app's too: the chrome draws the one
  the state names ("Refuse…", "Cancel", "Dismiss"), and no element builds a decline of its own. A
  button that sends an action (`CardAction`) may carry the agent's label, since its click only sends
  the agent a message.
- **SVG.** It is sniffed strictly on the service (above), and no element draws one: image and
  file_preview refuse it, and the agent renders it to a PNG or a PDF first.
- **Images.** An image of a card is decoded through `RowImages` only, with the media type of its
  asset: it decodes PNG, JPEG, HEIC, GIF and WebP whose bytes are the type declared, of 100
  megapixels at most, at 4096 pixels at most on the long edge. A fetch task decodes it off the main
  thread with `image(for:data:maxPixelSize:mediaType:)`; the layout reads
  `cachedImage(for:maxPixelSize:)` and draws its placeholder until the image is there.
- **Files.** An element reads files only through `Site`, which refuses what leaves the worksite,
  even through a symbolic link, and anything but a regular file. The asset route serves with
  `nosniff` and a sandbox policy, and only to the owner of the session. In the app, a file of the
  worksite opens through `SafeFile` (`context.openFile`): a document opens in its app; an app, a
  bundle, a script, an installer, a file that opens another address or one with an execute bit is
  shown in the Finder instead, never run. An element hands a path of the worksite to the Mac only
  through the seams of `CardContext` (`openFile`, `revealFile`, `openTerminal`), never through
  NSWorkspace. Each goes through `worksiteFile`, which resolves every symbolic link of the path and
  of the worksite folder (`realpath`) and refuses the path unless its real target is inside the real
  folder: a link that leads out, the last part of the path or a folder in its middle, is refused,
  and so is a link that leads nowhere; a link that stays in the worksite is fine. `openTerminal`,
  which starts a shell, opens a folder only, one by `lstat`, so even a link that stays inside
  fails. An asset is written in clear only by `context.file`.
- **Text.** A prompt, a response, a key or a token is never logged or stored in clear
  (AGENTS.md); a card body is the user's content and is logged by size alone. An error never quotes
  the content of a card or an answer.

## Visual rules of cards

The owner approved the chrome. An element copies it and adds nothing to it.

- A card is native macOS with the metrics of the transcript: one grey surface, nothing nested in
  it, no pills, capsules or tinted tags, no big paddings, no border.
- The header symbol is always the secondary grey of the tool rows, never the accent, in every
  state. A waiting card is told by its footer buttons alone: no tint, no outline, no word, and the
  default button in the accent.
- An answered, declined, cancelled or lost card folds into one grey line: state icon, title, the
  short answer and the time, which the reader opens. Nothing pulses.
- The body starts under the title. The faint `CardBody.well` holds code or a command only. Draw a
  link as the text of the transcript draws it.
- A body SwiftUI draws (`CardBody.slot`) paints the surface of the card (`Theme.surfaceSecondary`)
  under itself, since the poster stays drawn under the slot; the poster's click is named by the
  verb of the element (`activateLabel`: "Play", "Fill in").
- A button under the pointer lights up over the grey of the card, as a button of a tool row does.
- A colour is never the only carrier of a meaning (a tone, a delta, a series): add a sign, a shape
  or text, and put the tone into the spoken label of VoiceOver.
- An element renders next to real rows of the conversation and self-critiques before it shows
  anything. The owner judges each element in light and dark before it merges.
- Strings are English in code and French in the catalog of the element, in the register of "tu".
- Nothing is shown when there is nothing to show: no "none", no zero counter.

## Screenshots

`colony run card-shots -- <element>` renders the cards of one element, and
`colony run card-shots -- all` renders them all, into `.build/card-shots/`; a run of one element
replaces the PNGs of that element alone. Each PNG, at twice the size, draws the card after a
message of the user and a tool row, as the conversation does:

- `<fixture>-light.png` and `<fixture>-dark.png`;
- for an asking card, also `<fixture>-answered-light.png` and `-dark.png`, its collapsed state, with
  the `answer` and `answerTime` its fixture carries (the fixture stays `CARD_STATE_WAITING`; pick a
  date days before today, which the line writes as a date);
- for a card whose element hosts a view, also `<fixture>-active-light.png` and `-dark.png`: the card
  laid out active, its view rendered by SwiftUI (`ImageRenderer`) into its slot.

The fixture of an element is `swift/Features/Tests/ChatTests/Cards/<element>.json`, a
`Hubloo_V1_Card` in JSON; more cases of it are `<element>-<case>.json` (`diagram-sequence.json`),
which a run of the element renders too. Each asset a fixture lists is read from the file next to it,
`<fixture>.<asset name>`, which `context.file` gives as well, so a recording shows its first frame:
a card that lists a video is laid out again after the first command its element runs. An asset
without its file draws missing. The assets of each fixture are held under the machine `shots` and
the session `ses_<fixture>`, so two fixtures that list the same asset id never swap images. Times
are drawn in UTC (the script sets `TZ=UTC`), text in English.

A card is laid out as on a machine of no folder, the look of a remote session, unless its fixture
lists `worksite` beside the fields of its card: the paths of the files and the folders the card
names (a folder ends with a slash), which the suite creates empty in a temporary folder `hubloo`,
then lays the card out on this Mac (`isLocal`) in that folder. open, diff and code_tour list theirs,
so their shots show the buttons and the paths a click opens.

The command runs the `CardShots` suite of `ChatTests`, which is skipped unless
`HUBLOO_CARD_SHOTS_DIR` names a folder. It lays the rows out off the main thread, at the default
width of the chat and the actual zoom, on the surface of the chat, and renders them through
`RowSnapshot` of the design system. It is a check of looks, not a test: it never fails on pixels.
The shots go in the report of the element.
