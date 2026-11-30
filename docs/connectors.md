# Connectors

A connector is an outside service a session works with (`internal/connector`). It says how the app
obtains a credential for it (`AuthMethod`) and which capabilities it offers, each a separate
interface (`PullRequests`, `Checks`). The `Registry` picks the connector of a session from the host
of its git remote. GitHub (`internal/connector/github`) is the only connector today.

## Credentials

- The service never logs in. The app drives the login the `AuthMethod` describes (for GitHub, the
  device flow of the Hubloo GitHub App, client id `HUBLOO_GITHUB_CLIENT_ID`, tokens that do not
  expire), keeps the token in the iCloud Keychain, and sends it in the credentials of the settings
  snapshot of each session (`github` for GitHub). The credentials stay in the service: they never
  reach the runner or the agent.
- A `Credential` is opaque: it prints as a placeholder and only the connector reads its secret. The
  caches and rate limits of a token are keyed by a hash of it.

## The GitHub App

The app logs in to GitHub as the GitHub App "Hubloo", by the device flow: it needs the public client
id of that app, built into its Info.plist (`HublooGitHubClientID`) from the build setting
`HUBLOO_GITHUB_CLIENT_ID`. A client id is public, not a secret, but it stays out of the code: a
build without one cannot log in, and the Intégrations settings say that GitHub is not configured in
this build, so the pull requests, the checks and the archiving on merge stay off.

### Creating it, once

On github.com, under the account that owns Hubloo: Settings → Developer settings → GitHub Apps →
New GitHub App (for an organization: the organization's Settings → Developer settings → GitHub
Apps).

| Field                                             | Value                                                   |
| ------------------------------------------------- | ------------------------------------------------------- |
| GitHub App name                                   | `Hubloo`                                                |
| Homepage URL                                      | `https://github.com/hubloo/hubloo`                      |
| Callback URL                                      | empty                                                   |
| Expire user authorization tokens                  | **unchecked**: the tokens never expire, nothing rotates |
| Request user authorization (OAuth) during install | unchecked                                               |
| Enable Device Flow                                | **checked**                                             |
| Setup URL                                         | empty                                                   |
| Webhook → Active                                  | **unchecked**: no webhook, the poller reads GitHub      |
| Repository permissions → Contents                 | Read-only                                               |
| Repository permissions → Pull requests            | Read-only                                               |
| Repository permissions → Checks                   | Read-only                                               |
| Repository permissions → Commit statuses          | Read-only                                               |
| Repository permissions → Metadata                 | Read-only (mandatory)                                   |
| Organization and account permissions              | none                                                    |
| Where can this GitHub App be installed?           | Any account                                             |

These are the permissions of `Auth` in `internal/connector/github`; the app writes nothing. Create
the app, then copy the **Client ID** of its page (`Iv23li…`, not the App ID). No client secret and
no private key are needed: the device flow uses neither.

A token of a GitHub App only reads the repositories the app is installed on: each user installs
Hubloo on their account or organization (`https://github.com/apps/hubloo/installations/new`) and
picks the repositories.

### Where the client id goes

- A local build (`make mac`, or Xcode): `apps/mac/Local.xcconfig`, which git ignores and
  `apps/mac/Hubloo.xcconfig` includes, holding the line `HUBLOO_GITHUB_CLIENT_ID = Iv23li…`. Or
  for one build, `HUBLOO_GITHUB_CLIENT_ID=Iv23li… make mac`, which wins over the file.
- The releases: the repository variable `HUBLOO_GITHUB_CLIENT_ID`,
  `gh variable set HUBLOO_GITHUB_CLIENT_ID --body Iv23li…`.

## GitHub: GraphQL, without ETag

GitHub is read through its GraphQL API, without webhooks.

- One query per watched branch reads its open pull requests and its newest ones, with the check
  runs and commit statuses of their head commit: one point of the GraphQL rate limit.
- The REST API answers conditional requests (a `304` to an `If-None-Match` costs nothing), but it
  takes one request for the pull requests, one for the check runs and one for the statuses, and the
  checks change at every refresh while they run, which is when the poller refreshes most. GraphQL
  has no ETag; the checks the query reads are kept 5 s so that `ForCommit` answers from them, and a
  refresh costs one request.
- An open pull request wins over a newer closed one; pull requests from forks
  (`isCrossRepository`) are skipped, since forks may reuse the name of the branch.
- GitHub lists at most 100 checks of a commit; the count and the overall status of the rollup still
  cover them all (`CheckSummary.Total`, `CheckSummary.Overall`).
- The checks are titled "GitHub": they mix the jobs of Actions, the check runs of other GitHub Apps
  and commit statuses.

### Errors and the rate limit

| GitHub answers                            | The connector returns                        |
| ----------------------------------------- | -------------------------------------------- |
| `401`                                     | `ErrUnauthorized`                            |
| `200` with a `FORBIDDEN` error            | `ErrForbidden`                               |
| `404`, or a `NOT_FOUND` error             | no pull request, no checks                   |
| `403`, `429`, or a `RATE_LIMITED` error   | `RateLimitError` (is `ErrRateLimited`)       |
| fewer than 50 requests left in the window | `RateLimitError` until the reset, no request |
| anything else, or no answer               | a wrapped error                              |

A rate limit lasts until `Retry-After` when GitHub sends it, until the reset of the window once its
quota is spent, and a minute otherwise (a secondary limit often says neither).

## The poller

The `Poller` refreshes the pull request and the checks of each watched target (repository, branch,
credential) and publishes an `Update` only when something changed:

| State                                                  | Pace            |
| ------------------------------------------------------ | --------------- |
| checks running and the session shown (`SetFocus`)      | 15 s            |
| pull request open                                      | 60 s            |
| no pull request                                        | 5 min           |
| pull request merged or closed                          | stopped         |
| rate limited                                           | until the reset |
| credential refused (`ErrUnauthorized`, `ErrForbidden`) | stopped         |

`Poke` refreshes at once, even a stopped target: after an agent pushes or opens a pull request. An
`Update` carries the problem of the last refresh, so that the app can offer to log in again.

## The inspector

The inspector (`internal/inspector`) watches the branch each session works on, once its remote has
a connector and the settings of the session a credential for it; the default branch is not watched.
The sessions of one branch share one watch, quick while the app shows one of them
(`POST /v1/sessions/{id}/view`). A shell command of the agent that may change the pull request (a
push, `gh pr create`, `gh pr merge`) pokes it.

The git state the inspector journals for a session carries the pull request of its branch (its
number, its state, draft included, and its checks summed up), which the sidebar draws: a new git
state goes out when the pull request or the sum of its checks changes, not at every check.

A session whose settings archive it on merge is archived when its pull request is seen going from
open to merged, once the turn of its agent ends. A branch left while its pull request was open, as
after `gh pr merge --delete-branch`, has its pull request read one last time, since the watch of
the next branch would never see the merge.

## Not yet

- One query per target: the branches of one repository are not grouped into one query yet.
- No connector state (connected, refused, rate limited) outside the updates of the poller.
- The checks of a branch without a pull request are not read: the poller knows no head commit
  without one.
