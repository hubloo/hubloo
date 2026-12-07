# Cards

A card is a block of native content the agent shows in the conversation, or a question it asks the
user through one. The agent reaches cards through tools of the hubloo MCP server (`show_timeline`,
`request_approval`, …); the service checks what it sends, stores a card as an item, and the app
draws it. Nineteen elements build on one base. This document is the manual of both: what a card
does from the call of its tool to its end, what an element may and may not touch, and the rules
every element follows.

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
is the kind's (`approval`, `choice`, `form`, `annotation`). The answer is required unless the card
is declined, and an answer in words (`text`) is refused there: only a message answers in words.

### Decline

Every asking card can be declined, and a refusal is always a decline: "Refuse…" of
`request_approval` (which asks the user for an optional reason), "Cancel" of `ask_form` and
dismissing `ask_choice` (which decline at once). The chrome draws the decline button, and its label
is the app's. So ANSWERED always means the user went along, and the folded line colours follow.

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
  are zero for HEIC, SVG and videos, which an element sizes otherwise.
- **Snapshots.** `Site.Asset` copies the file when the card is shown: the agent may change or delete
  it afterwards. `Site.Read` content is embedded in the body, not an asset. Assets are stored once
  per distinct content of a user (`card_blobs`) and once per use in a session (`card_assets`); a
  fork copies the rows, never the bytes; the purge removes them with their last session
  (persistence.md).
- **What counts against the session.** An asset counts from the call of `Site.Asset`, whatever
  becomes of the card: call it last in `Build`, after every check that may refuse the input. A keyed
  card replaced with new assets keeps the old ones counted, so a card refreshed often shows few or
  small images.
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
| approval     | `request_approval` | ask  | drawn           | none              | `cards/approval.proto`     | `approval`    |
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
| file_preview | `preview_file`     | show | drawn thumbnail | PDF, SVG, fonts   | `cards/file_preview.proto` | `filepreview` |
| annotation   | `annotate_image`   | ask  | hosted          | image             | `cards/annotation.proto`   | `annotation`  |
| deck         | `present`          | show | drawn           | images            | `cards/deck.proto`         | `deck`        |

"Drawn" is laid out in `RowLayout`s; "hosted" is a SwiftUI or AppKit view in the slot of the card,
behind a drawn poster until the reader activates it. The proto files are under
`proto/hubloo/v1/`, the Go packages under `internal/card/`. The Swift name of an element is its name
in CamelCase (`CodeTour`, `FilePreview`); its fixture keeps the name of the table
(`code_tour.json`).

What each element must know:

- **timeline** and **approval** are the references: copy their structure file for file. A timeline
  draws the links of its events through the safe-link check. An approval takes a `verb` the app
  labels, and `destructive` makes its button red; `action` is text and never a button.
- **image**: one image or a gallery of up to 12; a click opens Quick Look in the app. SVG is sniffed
  strictly and rendered without scripts.
- **metrics**: 2 to 6 tiles. The tone of a delta comes from `better: higher` or `lower`, and a delta
  always carries an arrow and a sign.
- **open**: chips that open a file, a URL or an app on the Mac (NSWorkspace). Paths are relative to
  the worksite, which the app resolves from the folder of the session (`CardContext.folder`). It is
  off for a remote machine (`CardContext.isLocal`), and asks before it opens a URL that is not
  local.
- **choice**: 2 to 4 options, `recommended`, `multiple` and `allow_other`; the keys 1 to 4 act only
  while the card has the focus. Dismissing it declines. Its options are answers, never approvals.
- **table**: the sort is state of the chat; 8 rows, then a fold; copy as CSV or as Markdown.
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
- **form**: up to 5 fields (text, choice, toggle, number), defaults and an error per field. "Cancel"
  declines at once; the button that submits reads a fixed "Send".
- **recording**: an AVPlayerView in the slot, the poster frame drawn; chapters. A video asset has
  no size in pixels: the element reads it from the bytes in the app.
- **file_preview**: a thumbnail made in the app, Quick Look on a click. SVG is sniffed strictly and
  rendered without scripts.
- **annotation**: the answer carries the marks (box, arrow, pen, text) in image pixels and the notes,
  and the agent reads them as text from `Reply`. The base gives no write into the worksite, so the
  annotated image is not written there in this release.
- **deck**: one slide in the thread and the deck full screen in a window of its own; slides in
  Markdown with a few layouts, speaker notes.

Every element that asks reuses the pattern of `request_approval`: `card.Asking`, the `Reply` check,
the footer buttons of the chrome and the short answer of the folded line.

## Adding an element

### The files an element owns

An element changes only these files, where `<element>` is its name in the table, `<package>` its Go
package and `<Element>` its Swift name:

- `proto/hubloo/v1/cards/<element>.proto` (`view_card.proto` for view);
- `internal/card/<package>/`, its tests included;
- `swift/DesignSystem/Sources/DesignSystem/Transcript/Cards/<Element>.swift` (and more files named
  `<Element>…swift` there when it needs them);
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
   with `card.Required`, `card.Invalid` and `card.Link`, applies its limits and reads through
   `Site` (`Site.Asset` last); `Reply` for a kind that asks, with `var _ card.Asking[input] =
   kind{}`; its tests, `kindtest.Show` or `kindtest.Ask` first, then its own cases; its `Module`.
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
   `colony run card-shots -- <element>` (light, dark, and answered for a kind that asks), read with
   the eye next to real rows before anyone else sees them.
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
  takes the changes at or under its paths and says `Truncated`, and an image asset it decodes has
  its size.
- The service tells the agent about the cards in its system prompt
  (`internal/executor/claudecode/prompts/`), which has it search its tools with the query
  "+hubloo card" and 30 results; the description of a tool says when to use it, and that text is
  the job of the element.

## Versions of cards

`Card.component_version` is one version for the whole catalogue of cards (`card.ComponentVersion`
in Go, `CardRows.componentVersion` in Swift), and an app draws a card of a later version as its
title and fallback text. The first version of an element is version 1 and needs no bump: an older
app draws an unknown body as its fallback already. A bump is a change of the base, never of an
element: it would make every older app draw every card of every kind as its fallback, and two
elements bumping it would conflict (api-evolution.md).

## Security rules for elements

The agent writes what a card shows, and a card must not let it do more than show.

- **Links.** A link of a card is made with `card.Link` on the Go side, which refuses anything but
  http and https with a host and no user information, and drawn through `CardBody.link` on the
  Swift side, which applies the safe-link check of the text of a message (`SafeLink`): a web page
  or a mail address opens, and a `javascript:` or `file:` address is drawn as plain text. An element
  never opens an address of its own.
- **Buttons that answer.** Text the agent wrote never labels a button that answers a question: the
  words "Approve" or "Delete" would be the agent's to choose, and a button could say "Cancel" while
  it approves. The app owns the labels: an approval takes a verb of `ApprovalVerb`, which the app
  words in its own language, the options of a choice are answers rather than approvals, and a form
  submits with a fixed "Send". A decline label is the app's too ("Refuse…", "Cancel"). A button
  that sends an action (`CardAction`) may carry the agent's label, since its click only sends the
  agent a message.
- **SVG.** It is sniffed strictly on the service (above) and rendered in the app without scripts or
  external references.
- **Files.** An element reads files only through `Site`, which refuses what leaves the worksite,
  even through a symbolic link, and anything but a regular file. The asset route serves with
  `nosniff` and a sandbox policy, and only to the owner of the session.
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
- A colour is never the only carrier of a meaning (a tone, a delta, a series): add a sign, a shape
  or text, and put the tone into the spoken label of VoiceOver.
- An element renders next to real rows of the conversation and self-critiques before it shows
  anything. The owner judges each element in light and dark before it merges.
- Strings are English in code and French in the catalog of the element, in the register of "tu".
- Nothing is shown when there is nothing to show: no "none", no zero counter.

## Screenshots

`colony run card-shots -- <element>` renders the card of one element, by the name of its fixture,
and `colony run card-shots -- all` renders them all, into `.build/card-shots/`:

- `<element>-light.png` and `<element>-dark.png`, at twice the size;
- for an asking card, also `<element>-answered-light.png` and `-dark.png`, its folded state.

The command runs the `CardShots` suite of `ChatTests`, which is skipped unless
`HUBLOO_CARD_SHOTS_DIR` names a folder. It lays each fixture
(`swift/Features/Tests/ChatTests/Cards/<element>.json`) out at the default width of the chat, at
the actual zoom, on the surface of the card of the chat, and renders it through `RowSnapshot` of
the design system, as `DrawnPreview` does. A hosted body is rendered into its slot. It is a check
of looks, not a test: it never fails on pixels. The shots go in the report of the element.
