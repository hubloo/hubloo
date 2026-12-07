# Cards

A card is a block of native content the agent shows in the conversation, or a question it asks the
user through one. The agent reaches cards through tools of the hubloo MCP server (`show_timeline`,
`request_approval`, …); the service checks what it sends, stores a card as an item, and the app
draws it. Nineteen elements build on one base. This document is the manual of both.

## Vocabulary

| Term         | Meaning                                                                              |
| ------------ | ------------------------------------------------------------------------------------ |
| Card         | a block of native content the agent shows; one item of the conversation              |
| Kind         | one kind of card: its tool, its input, how the input becomes a card; one per element |
| Element      | Tool                                                                                 | Kind | Rendering       | Assets            |
| ------------ | ------------------                                                                   | ---- | --------------- | ----------------- |
| timeline     | `show_timeline`                                                                      | show | drawn           | none              |
| approval     | `request_approval`                                                                   | ask  | drawn           | none              |
| image        | `show_image`                                                                         | show | drawn           | images            |
| metrics      | `show_metrics`                                                                       | show | drawn           | none              |
| open         | `open`                                                                               | show | drawn           | none              |
| choice       | `ask_choice`                                                                         | ask  | drawn           | optional previews |
| table        | `show_table`                                                                         | show | drawn           | none              |
| compare      | `compare_images`                                                                     | show | drawn           | 2 images          |
| diff         | `show_diff`                                                                          | show | drawn           | none              |
| code_tour    | `code_tour`                                                                          | show | drawn           | none              |
| view         | `show_view`                                                                          | show | drawn or hosted | none              |
| summary      | `complete_session`                                                                   | show | drawn           | images            |
| chart        | `show_chart`                                                                         | show | drawn           | none              |
| diagram      | `show_diagram`                                                                       | show | its PR decides  | none              |
| form         | `ask_form`                                                                           | ask  | hosted          | none              |
| recording    | `show_recording`                                                                     | show | hosted          | video             |
| file_preview | `preview_file`                                                                       | show | drawn thumbnail | PDF, SVG, fonts   |
| annotation   | `annotate_image`                                                                     | ask  | hosted          | image             |
| deck         | `present`                                                                            | show | drawn           | images            |

What each element must know:

- **timeline** and **approval** are the references. A timeline draws the links of its events
  through the safe-link check. An approval takes a `verb` the app labels, and `destructive` makes
  its button red; `action` is text and never a button.
- **image**: one image or a gallery of up to 12; a click opens Quick Look in the app. SVG is
  sniffed strictly (Assets) and rendered without scripts.
- **metrics**: 2 to 6 tiles. The tone of a delta comes from `better: higher` or `lower`, and a
  delta always carries an arrow and a sign.
- **open**: chips that open a file, a URL or an app on the Mac (NSWorkspace). Paths are relative to
  the worksite, which the app resolves from the folder of the session. It is off for a remote
  machine (`isLocal`), and asks before it opens a URL that is not local.
- **choice**: 2 to 4 options, `recommended`, `multiple` and `allow_other`; the keys 1 to 4 act only
  while the card has the focus. Dismissing it declines. Its options are answers, never approvals.
- **table**: the sort is state of the chat; 8 rows, then a fold; copy as CSV or as Markdown.
- **compare**: side by side, with a slider or an overlay that may be hosted; `Build` checks that
  the two images have the same size.
- **diff**: the hunks come from `Site.Diff`, never from the text of the agent; notes per hunk. It
  says when it truncates (below).
- **code_tour**: the snippets are read at show time with `Site.Read`, with their lines; the step
  is state of the chat.
- **view**: wraps the existing `View` of the catalogue; its buttons are card actions. Its proto
  file is `cards/view_card.proto`, and the card reads like the views of the modules
  (swift-style.md).
- **summary**: `complete_session` already exists as a builtin tool. The element enriches it with
  optional fields and shows a summary card, and never registers a second tool. The call that
  exists today keeps working, and the changes are counted from `Site.Diff`.
- **chart**: line or bar, up to 4 series, one axis, a fixed order of colours checked for colour
  blindness; hover is hits. A drawn chart strokes with `.stroke(RowPath(path), …)`, since
  `CGPath` is not `Sendable`.
- **diagram**: the hardest element; its agent writes its approach in the pull request before
  building. It may draw a native subset of a language, or render a bundled one to an image.
- **form**: up to 5 fields (text, choice, toggle, number), defaults and an error per field. "Cancel"
  declines at once; the button that submits reads a fixed "Send".
- **recording**: an AVPlayerView in a slot, the poster frame drawn; chapters.
- **file_preview**: a thumbnail made in the app, Quick Look on a click. SVG is sniffed strictly and
  rendered without scripts.
- **annotation**: the answer carries marks (box, arrow, pen, text) in image pixels, and notes. The
  service also writes the annotated PNG into the worksite and gives the agent its path, since a
  tool result is text only.
- **deck**: one slide in the thread and the deck full screen in a window of its own; slides in
  Markdown with a few layouts, speaker notes.

The Go package of an element has the name of the element without its underscore (`codetour`,
`filepreview`).

Notes that apply to more than one element:

- Every element that asks reuses the pattern of `request_approval`: `card.Asking`, the `Reply`
  check, the footer buttons and the short answer of the collapsed line.
- `GitRepository.Changes` stops at 500 files without saying so; `show_diff` must say when it
  truncates. Its paths are relative to the repository root, and `Site.Diff` narrows them to the
  worksite.
- `Site.Diff` compares the worksite with the default branch of its origin: the commits since the
  merge base, plus uncommitted and untracked changes; against `HEAD` without an origin.

## Writing the Go side

- Check every input with the helpers of `internal/card`, so all elements read the same:
  `card.Required(field, value, max)` trims, counts characters and wraps `ErrInvalidInput`;
  `card.Invalid(format, args…)` wraps `ErrInvalidInput`; `card.Link(label, url)` makes a
  `CardLink` from an http or https address with a host and no user information, and nothing else.
  The text of an input error is read by the agent, which fixes its call.
- A `Reply` error never quotes the answer: the API tells the app that the card refuses it, and
  nothing more. `Reply` is pure: it runs once as the check of an answer, against the card as
  drafted, and again for the text the agent reads, against the card as it ended; it reads only the
  body of the card and the answer.
- A card that asks sets no key.
- A tool depends only on a narrow adapter it needs, never on `importer` or `history` (Fx: the tools
  are built before the services they would drag in).
- Logs carry ids, kinds, sizes and states, never an input, a title, a body or an answer.
- The service tells the agent about the cards in its system prompt
  (`internal/executor/claudecode/prompts/`); the description of a tool says when to use it, and that
  text is the job of the element.

## Security rules for elements

The agent writes what a card shows, and a card must not let it do more than show.

- **Links.** A link of a card is drawn through `CardBody.link`, which applies the safe-link check
  (`SafeLink`, the one the text of a message passes): a web page or a mail address opens, and a
  `javascript:` or `file:` address is drawn as plain text. The Go side refuses the rest with
  `card.Link`. An element never opens an address of its own.
- **Buttons that answer.** Text the agent wrote never labels a button that answers a question: the
  words "Approve" or "Delete" would be the agent's to choose, and a button could say "Cancel" while
  it approves. The app owns the labels: an approval takes a verb of `ApprovalVerb`, the options of
  a choice are answers rather than approvals, and a form submits with a fixed "Send". A decline
  label is the app's too ("Refuse…", "Cancel"). A button that sends an action (`CardAction`) may
  carry the agent's label, because its click only sends the agent a message.
- **SVG.** It is sniffed strictly on the service and rendered in the app without scripts or
  external references.
- **Assets.** An element reads files only through `Site`, which refuses what leaves the worksite.
  The asset route serves with `nosniff` and a sandbox policy, and only to the owner of the session.
- **Text.** A prompt, a response, a key or a token is never logged or stored in clear
  (AGENTS.md); a card body is the user's content and is logged by size alone.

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

`colony run card-shots -- <element>` renders the card of one element, and
`colony run card-shots -- all` renders them all, into `.build/card-shots/`:

- `<element>-light.png` and `<element>-dark.png`, at twice the size;
- for an asking card, also `<element>-answered-light.png` and `-dark.png`, its collapsed state.

The command runs the `CardShots` suite of `ChatTests`, which is skipped unless
`HUBLOO_CARD_SHOTS_DIR` names a folder. It lays each fixture
(`swift/Features/Tests/ChatTests/Cards/<element>.json`) out at the default width of the chat, at
the actual zoom, on the surface of the card of the chat, and renders it through `RowSnapshot` of
the design system, as `DrawnPreview` does. A hosted body is rendered into its slot. It is a check
of looks, not a test: it never fails on pixels. The shots go in the report of the element.
