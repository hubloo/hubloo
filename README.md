# Hubloo

Hubloo is a native macOS app to drive Claude Code agents. Each Mac runs the hubloo service, which
keeps its sessions in its own database and runs each agent session in a runner process; the app
displays the sessions and sends your commands to the service, over a Unix socket.

- The app, in SwiftUI, for macOS 26.
- The service and its command line, one binary (`hubloo serve`, `hubloo doctor`, `hubloo version`,
  `hubloo events`).
- The runner of one agent session, in TypeScript compiled by Bun, on the Claude Agent SDK. It
  starts Claude Code as a separate executable.

The app speaks English and French, following the language of the Mac.

<!-- Screenshot: the main window, sidebar, chat and inspector. -->
<!-- Screenshot: a permission dock under the chat. -->
<!-- Screenshot: the search (⌘K). -->

## Requirements

- macOS 26, on Apple Silicon.
- Claude Code installed (`claude` in `PATH` or a usual install location), recent enough for the
  runner: `hubloo doctor` says whether it is.
- Claude Code logged in, or an Anthropic API key entered in the settings of the app (Settings →
  Claude → API key).

## Install

Hubloo publishes no release: you build it yourself, from source.

### From source

You need Go (the version of `go.mod`), Bun (`.bun-version`), Node 22 or later with pnpm, Xcode 26
and XcodeGen.

```sh
make install   # the JS dependencies and the git hooks
make mac       # the runner, the service, then the app that embeds them, optimized
```

`make mac` builds the app optimized: unoptimized, it decodes the sessions forty times slower;
`make mac-debug` builds it so, for the debugger. It is signed ad
hoc: it runs on the Mac that built it, and keeps your API key, GitHub token and session environment
in the login keychain of this Mac, unsynced, since the iCloud Keychain serves only an app signed by
a team; after a rebuild it cannot read them back (see Privacy and security). `make help` lists
every target.

### Build it yourself, signed

To keep your secrets in the iCloud Keychain, or to give the app to others, sign it with your own
Apple Developer certificate: Hubloo ships none.

1. Join the Apple Developer Program, and create an "Apple Development" and a "Developer ID
   Application" certificate (Xcode → Settings → Accounts → Manage Certificates).
2. Register the App ID `com.hubloo.app` for your team, create a Developer ID provisioning profile
   of it, and install that profile.
3. Store your notarization credentials once:
   `xcrun notarytool store-credentials <profile> --apple-id <your Apple ID> --team-id <team>`.
4. Copy the example local configuration of the app (git ignores your copy), then fill in your
   team, the identities, the profile and the notarization profile.
5. `make mac XCODEBUILD_FLAGS=-allowProvisioningUpdates` the first time, `make mac` afterwards.
6. `make dmg VERSION=X.Y.Z`: a signed, notarized and stapled disk image.

[Releases](docs/release.md) explains every key, the keychain group, and how to serve your own
updates through Sparkle; without a feed, the app never checks for updates.

### Share it with your team

Whoever distributes Hubloo runs their own bucket of updates, a Cloudflare R2 bucket, with their own
certificate and Sparkle keys. Once the bucket, its credentials in your keychain and your keys are
set up, `make publish VERSION=X.Y.Z` builds a release signed with your Developer ID, notarizes it,
checks it, writes its signed update feed and uploads both; `DRY_RUN=1` shows what it would upload
first. Your colleagues install the app once, from the link of the latest disk image in your bucket,
and it updates itself from then on. [Releases](docs/release.md) walks through the setup.

## First launch

As soon as it launches, the app does two things at once:

- **The service**: the app registers the service as a LaunchAgent (`com.hubloo.service`), which
  runs in the background, window closed or not. macOS asks you to allow it: the app shows a sheet
  explaining why, whose **Ouvrir les Réglages** button opens System Settings → General → Login
  Items & Extensions, where you turn Hubloo on.
- **Onboarding**: a first name and the color of the avatar that shows its first letter.

The app also registers itself as a login item, once, so that it opens when you log in; you can turn
it off in the same System Settings page.

Then **history import**: the app offers to import the conversations Claude Code already holds on
this Mac, and the new ones as you write them in the terminal, so they show up
in the search. You can change this later in Réglages → Machines.

## Features

- **Sessions**: start one with ⌘N, in a folder of your choice. Mark as read, complete, duplicate,
  archive or delete a session from its menu or a swipe. A session can archive itself when its pull
  request is merged.
- **Folders**: the folder of every new chat joins your folders, which iCloud keeps the same on all
  your devices, each with its path on every machine you use it on: the same repository on two
  machines is one folder. A folder stays when its chats are gone, until you remove it from its
  menu, which touches neither the disk nor the chats in it. A new chat on another machine takes
  the path of the folder there, or lets you browse to it. The conversations imported from the
  terminal add no folder.
- **Chat**: the conversation of the agent, with its tools, as it works. `/` completes the commands
  and skills, `@` the files; the paperclip attaches files. Paste or drop screenshots and photos
  into the composer: the agent sees them, and the chat shows their thumbnails. On a new session,
  drop files anywhere on the window: the images go with the first message, the other files are
  mentioned with `@`.
- **Chats side by side**: drag a session from the sidebar onto the left or right half of a chat to
  form a group, its chats side by side, each with its own composer; the active one, outlined, is
  the one the inspector and the keys follow, and every chat answers its own questions. ⌘D opens a
  new chat on the right, in the same folder, which joins the group at its first message; ⌘-click
  adds a session to the group shown; ⌥⌘← and ⌥⌘→ move between the chats. ⌘W, or dragging a chat's
  title to the sidebar, takes it out of the group, and "Ungroup" in the sidebar undoes the whole
  group: closing never stops an agent. A group is one row of the sidebar and reopens as you left
  it; each Mac keeps its own groups. A chat keeps a readable width: the inspector steps aside, then
  the window widens, as far as the screen allows.
- **Docks**: when the agent asks to run a tool, asks questions or proposes a plan, a dock replaces
  the composer to answer it: allow or refuse, choose the answers, run, revise or refuse the plan.
- **History**: rewind to one of your messages (conversation and code, conversation only, or code
  only), fork a new session from it, or edit it and send it again.
- **Queue**: a message you write while the agent works reaches it at once, and the agent reads it
  at its next step, between two of its actions, or once its turn ends when none is left. Until
  then it waits at the end of the chat behind a clock, each in full with its images and in the order
  you wrote them: send one right away, as Ctrl+Enter does in Claude Code (the agent makes way for it
  at once, the others waiting going with it in the order you wrote them), edit it, its images back
  in the composer, or remove it. Stopping the agent sends the messages waiting next, all together,
  in that order.
- **Model, effort and mode**: switch the model, the effort and the permission mode of a session
  from the composer; the settings hold the defaults of new sessions.
- **Compaction while idle**: as Claude Code does in a terminal, a session left idle whose context
  holds 200,000 tokens or more is compacted 54 minutes after the last answer, shortly before its
  one-hour prompt cache expires, so your next message sends a summary rather than the whole
  conversation again at full price. It happens unseen: the chat shows its mark, and the session
  neither changes its state nor notifies you. A five-minute cache is never compacted. Turn it off
  with `"idleCompaction": false` in the `settings.json` of Claude Code, as for Claude Code itself.
- **Inspector**: the context window, the limits of your subscription, the machine the session runs
  on, the tasks and the sub-agents of the agent, the commands it left running in the background
  (the whole command under the pointer), the git state (branch, uncommitted lines, pull request),
  the CI checks and the commits of the branch. The pull request and the checks come from
  GitHub, once connected in Réglages → Intégrations: one login covers every repository your account
  can see. GitHub asks you to grant the `repo` scope, the only one that reads private repositories;
  it also allows writing, but Hubloo only reads. The button at the top right, or ⌥⌘I, hides the
  inspector and shows it again; the app remembers your choice.
- **Search** (⌘K): the sessions, the passages of the conversations and your folders. A passage
  opens its conversation; what the sub-agents wrote stays out of the results.
- **Zoom**: ⌘+ and ⌘- make the whole interface larger or smaller, the conversation included, from
  85 % to 150 %; ⌘0 puts it back to its actual size. The app remembers the zoom of each Mac. The
  chat text size of the settings multiplies with it.
- **Notifications**: when a session needs you (a tool to allow, a question, a plan, the end of a
  turn), when the agent declares the work done or fails; a sound at the end of a session, if you
  want it.
- **Shortcuts**: ⌘N new session, ⌘K search, ⌘↑ and ⌘↓ the previous and next session (or the start
  and end of a text you are writing), ⌘D a new chat beside, ⌥⌘← and ⌥⌘→ the previous and next
  chat, ⌘W takes the active chat out of its group, ⌥⌘I the inspector, ⌘+, ⌘- and ⌘0 the zoom; in the chat, Escape stops the agent and sends the queued messages, Escape twice
  rewinds, Return allows or validates, ⇧Tab switches the mode. Réglages → Raccourcis lists them.

## Privacy and security

- Your sessions stay on your Mac: the service keeps them in an SQLite database encrypted whole with
  a key of its own, in a file only you can read, in its own data folder.
- The app reaches the service only through a Unix socket in that folder, which only you can open
  (`0600`).
- No telemetry. Hubloo itself talks to no server of its own: only Claude Code reaches Anthropic,
  GitHub is reached once you connect it, and an app built with a feed of updates checks it.
- Your API key, your GitHub token and the environment of the sessions are kept in the iCloud
  Keychain by an app signed with your team, so a login on one Mac serves your others. An app
  without the keychain entitlement, as an ad hoc build, keeps them in the login keychain of the Mac
  instead, unsynced. An ad hoc build cannot read those another build wrote and never has macOS ask
  for them: remove the `com.hubloo.secrets` items in Keychain Access, then enter them again
  ([Releases](docs/release.md)). The other settings sync through iCloud. With each session, the app sends the
  service a snapshot of them, which the service keeps with the session in its encrypted database:
  the environment of the session with your API key, your connector tokens, and the `settings.json`
  of Claude Code. The service logs no prompt, response, key or token; `HUBLOO_DEBUG_RUNNER`, a switch
  for debugging Hubloo itself, keeps the stderr of the agents, prompts included, in a private file
  outside the logs (see [Configuration](docs/conventions/config.md)).

## Troubleshooting

- **`hubloo doctor`** checks that the service answers, that Claude Code is found, compatible and
  logged in (`claude auth status`, which calls no model), that the runner is found and that the data
  directory is private. It sees the login from your shell: a key exported there does not reach the
  agents, which take the variables of Claude Code from the app alone. The app embeds the command
  line.
- **A tool is missing for an agent**: the agents run with the environment of your login shell, as
  a terminal does, read when the service starts and again when an agent starts five minutes after.
  A shell that takes more than five seconds to start, or fails, leaves them the folders of the
  system and the usual ones of Homebrew and of your tools, and the log of the service says so.
- **The log of the service**: Console shows it, under Log Reports, in the Hubloo folder.
- **The service does not start after a rebuild**: launchd pins the code of the service it
  registered. The app registers it again when its build changes; if the service still stays
  silent, read [the service of a development build](docs/release.md#the-service-of-a-development-build).

## Contributing

Start with [AGENTS.md](AGENTS.md): it lists the conventions, the layout and the everyday commands
(`make build`, `make lint`, `make test`, `make generate`, `make drift`, `make mac`). Read the doc of
a topic before you touch it:

- [Architecture](docs/conventions/architecture.md), [Go](docs/conventions/go-style.md),
  [TypeScript](docs/conventions/ts-style.md), [Swift](docs/conventions/swift-style.md)
- [Persistence](docs/conventions/persistence.md), [Tests](docs/conventions/testing.md),
  [Comments](docs/conventions/comments.md), [Git](docs/conventions/git.md)
- [Configuration](docs/conventions/config.md), [Generated code](docs/conventions/generated.md),
  [API evolution](docs/conventions/api-evolution.md)
- [Releases](docs/release.md), [Connectors](docs/connectors.md)

## License

Hubloo is licensed under the [Apache License, Version 2.0](LICENSE).
