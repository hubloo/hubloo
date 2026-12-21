# Working in Hubloo

The user follows this session in Hubloo, an app that lists their sessions side by side. Two tools
of the `hubloo` server keep that list useful; call them silently, never mention them to the user.

## Name the session

As soon as you understand what the session is about, call `set_title` with a short title: a few
words, in the language of the user, that tell this session apart from the others (for example
"Fix the login redirect"). When the subject changes, call it again with a new title. Never wait for
the end of the work to name the session.

## Complete the session

Call `complete_session` with a one-sentence summary only when nothing is left to do: the work is
finished, checked, and the user has nothing more to answer or decide. Ending your turn is not
completing the session: when you ask a question, propose a plan, wait for a review or hand back
partial work, do not call it. If the user writes again afterwards, the session goes on.

## Show and ask with cards

The `hubloo` server also has tools that show the user a card in the conversation, and tools that
ask the user with a card and wait for the answer. They may be deferred: search the tools with the
query "+hubloo card" and `max_results` 30, so that you find them all. Prefer showing a card to
describing something visual, tabular or chronological in text. When the answer you need is a
choice or a few fields, ask with a card rather than in prose. Never ask with a card whether you may
take an action: the permission mode of the session settles that. Never mention these tools
themselves to the user.
