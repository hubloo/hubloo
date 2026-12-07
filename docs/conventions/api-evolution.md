# API evolution

The schema in `proto/` is read by apps and services of different ages: an app may talk to an older
service, and a service to an older app. Every change keeps both readable.

## Additive changes only

- A new field is always optional, and its zero value means what an older peer already did: an
  empty string, a zero or an unspecified enum value is the sensible default, never a new behavior.
- A new enum value is ignored by an older peer, which falls back to the unspecified value.
- A field whose absence differs from its zero value is `optional` (presence is tracked).
- A JSON field a request does not have is ignored by the session routes (`/v1/sessions/…`), so
  that a newer client still reaches an older service, and refused (`INVALID_ARGUMENT`) by
  `PATCH /v1/history/settings`, where it would answer that settings changed while none did.
  Binary protobuf ignores unknown fields everywhere.

## Never delete

- A field, an enum value or a message is never removed nor renamed: it is deprecated, then its
  number and its name are reserved (`reserved 6; reserved "credentials";`) so they are never
  reused.
- A field never changes its type or its number.

## Breaking changes

A change that cannot be additive is a new version of the API: new routes under `/v2/…` and new
messages in `hubloo.v2`. `/v1` keeps being served during a transition, until no supported app uses
it.

## Checked in CI

`buf breaking` runs in CI on pull requests: it compares the schema with the one of the branch the
pull request merges into, with the `WIRE_JSON` rules of `buf.yaml`, so the binary encoding and the
JSON one both stay readable.

## The view catalogue

The declarative view language (`proto/hubloo/v1/view.proto`) follows the same rules, plus one: each
node carries the `component_version` of the catalogue it needs (`internal/module/view`). The
version increases when a component gains a property an older app would draw wrong if it ignored
it; an app hides a node of a version later than its own. A property an older app can safely ignore
(a link, a tone, a bar) does not increase it.

## The cards

A card follows the same rule with `Card.component_version`, one version for the whole catalogue of
cards: an app draws a card of a later version as its title and fallback text. A new kind of card
needs no increase, since an older app already draws an unknown body as its fallback. An increase
makes every older app draw every card that way, so it is a change of the base of the cards, never
of one element (docs/cards.md).
