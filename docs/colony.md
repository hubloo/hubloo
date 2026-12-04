# Colony

[Colony](https://github.com/hubloo/colony) organizes the coding agents of a Mac: each agent works in
an environment of its own (a worktree of one shared clone, its installs ready), and the installs,
builds and tests of every agent go through one queue sized to the Mac. Hubloo uses it when it is
installed, and works exactly as without it otherwise.

## Worksites

Hubloo knows Colony through one concept of its own, the worksite (`internal/worksite`): the folder
the agent of a session works in. A provider gives sites, each in a sub-package named after its
technology:

| Provider | The site of a session                                                   |
| -------- | ----------------------------------------------------------------------- |
| `folder` | the folder its user chose, as Hubloo always did; it serves every folder |
| `colony` | an environment of Colony, for a git repository with a `colony.yaml`     |

The `Sites` of the service give a new session the site of the first provider that serves its
folder, else the folder itself. A provider that should have served the folder and failed leaves the
session in its folder, and the session is told why (`Placed.Declined`); one that does not serve it
(`WORKSITE_NOT_SERVED`) says nothing. A site given again, branched for a duplicate or a fork, or let go
goes through the provider that gave it; when that provider is gone or fails, the session works in
its folder.

## Finding Colony

The provider looks for `colony` in the `PATH` of the agents, the environment of the login shell of
the user (`internal/userenv`, config.md), then where `go install` puts it: `$GOBIN`, the `bin` of
each folder of `$GOPATH`, `~/go/bin`. It asks the colony it finds for its version through the client
of Colony, which starts the service of Colony when nothing answers, and uses it only when it serves
the API `v1` and gives environments.

- A colony found usable is asked again only once its executable changes (its path or its stamp:
  size, time, inode), as an update of Colony does.
- A colony found unusable (its service does not answer, or serves another API) is looked at again a
  minute later, or as soon as its executable changes: each look may start its service.
- A call that says the service went away or changed its API makes the next one look again.
- `colony agents` is read with the version: what it prints goes to the agents working in its
  environments, after their own instructions.

`hubloo doctor` says, from the shell it runs in, whether Colony is used, and why not:

```
✓ colony   v0.1.0 at /Users/you/go/bin/colony, used for the sessions it serves
- colony   not used: colony is neither in the PATH nor where go install puts it (go install github.com/hubloo/colony@latest)
- colony   at /Users/you/go/bin/colony, not used: colony v0.9.0 serves the API v2, and hubloo speaks v1: update the older of the two
- colony   at /Users/you/go/bin/colony, not used: colony v0.1.0 gives no environments yet: update it
```

A colony not used fails no check: the sessions work in their folders.

The client is the public Go client of Colony (`github.com/hubloo/colony/pkg/client`), on the root
the `COLONY_ROOT` of the environment of the agents names, else `~/.colony`. The version of it Hubloo
pins reads the version and the events of the service, and gives no environments yet: until it does,
`hubloo doctor` says so (`COLONY_NO_ENVIRONMENTS`), and every session works in its folder.

## The environment of a session

The `colony` provider serves a folder that lies in a git repository with a `colony.yaml` at its root,
once Colony is found usable. A folder without the file is not served, and Colony is not even looked
for; without a usable Colony, no folder is served, whatever it holds, and nothing is said: the
session works in its folder exactly as without Colony. For a folder it serves:

1. It gives Colony the URL of `origin` as the configuration of the repository writes it: Colony
   clones from the origin, never from the folder of the user, which it neither reads nor writes. The
   first clone takes as long as it takes. The URL may carry credentials: it is never logged, stored
   nor shown.
2. It asks for an environment named after the session (`ses-…`, lowercase letters, digits and
   dashes, at most 63 characters), on a new branch `hubloo/<environment>` from the default branch of
   the origin. The agent sees neither the branch the folder of the user is on nor its commits not
   pushed.
3. The agent works in the worktree of the environment, in the same folder of the repository as the
   one the user chose when the worktree has it, else at its root.

Hubloo decides from the `colony.yaml` of the folder of the user; Colony reads the one of the default
branch of the origin. When the origin has none yet (`NO_COLONY_FILE`), or the repository has no
origin (`NO_ORIGIN`), the provider, Colony being usable, declines: the session works in its folder,
and the conversation says why.

- **Given again**, as the agent of a session starts once more: the environment while it is there;
  else made again on its branch; else, the branch gone too (merged and deleted), made anew from the
  default branch, which the session is told (`Site.Renewed`).
- **Branched**, for a duplicate or a fork: a new environment on a branch of its own from the last
  commit of the environment of the source (the work it did not commit stays there); from the branch
  of the source when its environment is gone; from the default branch when both are.
- **Let go**, once the session is archived or deleted: the environment is removed, and the branch
  the agent left it on kept for a later start. Colony refuses while the environment holds commits
  not pushed (`UNPUSHED_WORK`) or changes not committed (`UNCOMMITTED_WORK`): the environment is
  kept, unless the user discards it.
