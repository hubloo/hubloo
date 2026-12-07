# Remote machines

A service is reached by the app of its own Mac through its Unix socket, and by the apps of the
people paired with it through a network port. This document is the contract of that network port:
the modes it opens in, how a person proves who they are, how a person is paired, what only the
socket serves, and how a Mac without a screen installs and updates the service. The service and
the app both follow it to the byte.

## The security model

- **Who can do what.** Whoever has a shell on the machine under the account of the service
  administers it: the Unix socket and `hubloo pair` are theirs. A paired person reaches the
  network listener only, and sees only their own sessions and search.
- **Execution is direct.** The agents of every person run under the account of the service, in
  its folders. An agent can therefore read the files of the machine, reach the Unix socket and so
  administer the service, and read the data of the other people from the disk, their homes of
  Remember among them (remember.md). The people paired
  with a machine trust each other; `hubloo pair` reminds the administrator of it. Isolating them
  (a container per person) is a later mode of execution.
- **What the network sees.** In `mtls`, nothing but TLS. Behind Cloudflare, Cloudflare sees the
  requests in clear, but never the secrets of a session, sealed for the service.

## The listeners

The service serves one listener per way in. Each listener is a `Transport` (how it accepts
connections), an `Identity` (who a request acts for) and the routes it serves, assembled once at
start (`internal/transport`):

| Listener | Transport            | Identity                      | Routes                      |
| -------- | -------------------- | ----------------------------- | --------------------------- |
| socket   | `unixsocket`         | `local`: the default user     | the API and `/v1/admin/…`   |
| network  | `mtls` or `loopback` | `signed`: the key of a person | the API and `POST /v1/pair` |

- The socket is always served. The network listener is served only when a network mode is
  configured (`HUBLOO_NETWORK`).
- Each listener has its own `http.Handler`, built with its own identity. The handler of the socket
  (`api.NewSocketHandler`) marks every request with `identity.WithLocal`; nothing else does. What
  only the user of the socket may do checks `identity.IsLocal`, so a request that lacks the mark is
  refused: the check fails closed.
- On the network listener, the identity is checked before the router, for every route, the health
  and the machine included. A request refused gets `401 UNAUTHENTICATED` with the standard error
  envelope and nothing else: no version, no name of machine. A route the network listener does
  not serve answers the same `401` to a request without a valid signature, and `404 NOT_FOUND` to
  a signed one.
- `/v1/admin/…` is served on the socket only, `POST /v1/pair` on the network listener only.
  `/v1/keys` is served on both (on the socket, for the default user).

### The modes

`HUBLOO_NETWORK` is `off` (default), `mtls` or `cloudflare` (docs/conventions/config.md).

- **`mtls`**: listens on `HUBLOO_NETWORK_ADDRESS` (default `:7443`), TLS 1.3 only, ALPN
  `http/1.1`. The certificate of the service is self-signed, made at start from its signing key
  (below). A client certificate is required. On both sides only the public key of the certificate
  counts (its SubjectPublicKeyInfo): no chain, dates, names or self-signature are checked. The
  service lets a client through the handshake when the key of its certificate is the registered,
  unrevoked key of a person, or, while a pairing code is pending, whatever its key; it checks it in
  `tls.Config.VerifyConnection`, so that a resumed TLS session is checked again. A client let
  through only by a pending code reaches `POST /v1/pair` alone; every other route answers it
  `401`.
- **`cloudflare`**: listens on `127.0.0.1` at the port of `HUBLOO_NETWORK_ADDRESS`, in plain HTTP,
  for `cloudflared` on the same machine. Cloudflare terminates TLS and runs Cloudflare Access in
  front; the service neither installs nor configures `cloudflared`. _The app side of Cloudflare
  Access (the `Gate`) waits for its details from the owner._

`HUBLOO_PUBLIC_URL` is the address the apps reach the listener at, written in the pairing codes:
`https://100.96.140.41:7443` in `mtls`, `https://hubloo.example.com` behind Cloudflare.

## The keys

All the keys are ECDSA P-256: it is the curve the TLS stack of Apple takes for a client identity.
A public key travels as the DER of its SubjectPublicKeyInfo, with the uncompressed point, in its one
standard encoding (as Go's `x509.MarshalPKIXPublicKey` and CryptoKit's `derRepresentation` write
it); any other encoding of a key is refused with `400 INVALID_ARGUMENT`, so that a key has one key
id only. **The key id** of a key is the SHA-256 of that DER, base64url without padding.
`pkg/kit/p256` does both.

- **The key of a person** is made by the app the first time it adds a machine, and kept in the
  iCloud Keychain, synchronizable: every device of the person signs with it. A person may hold
  several keys while they change key.
- **The signing key of the service** proves the service: the certificate of `mtls`, the proof of
  the `Hello`, the signature of the sealing key. It is made at the first start and kept in the data
  directory, readable by the account of the service alone (`internal/serverkey`).
- **The sealing key of the service** opens the secrets the app seals for it. It is a separate P-256
  key, made and kept with the signing key.

`GET /v1/machine` (and the `Hello`) carries `Machine.keys`: the public signing key, the public
sealing key, and `sealing_key_signature`, the signature (`r‖s`) by the signing key over the SHA-256
of `"hubloo-sealing-key-v1" ‖ sealing public key`.

## Signed requests

Every request on the network listener but `POST /v1/pair` carries a signature of HTTP messages
(RFC 9421) by a key of a person, with the label `hubloo`:

```
Hubloo-Machine: mch_01…
Content-Digest: sha-256=:<base64 of the SHA-256 of the body>:
Signature-Input: hubloo=("@method" "@path" "@query" "hubloo-machine" "content-digest");created=1764769200;nonce="<base64url>";keyid="<key id>";alg="ecdsa-p256-sha256"
Signature: hubloo=:<base64 of r‖s>:
```

- The components are exactly these five, in this order, and the parameters exactly these four, in
  the order `created`, `nonce`, `keyid`, `alg`. Anything else, another label, or a second
  signature is refused. `@authority` is left out: Cloudflare and other proxies may rewrite the
  host.
- `@method` is the method in capitals. `@path` is the path as sent, percent-encoding kept (in Go,
  `r.URL.EscapedPath()`). `@query` is `?` followed by the query as sent, percent-encoding kept, or
  `?` alone without one.
- `Hubloo-Machine` is the identifier of the machine the request is meant for; the service refuses
  another. A request signed for Turing cannot be replayed on Tesla.
- `Content-Digest` is `sha-256` alone, always present, the digest of an empty body included (RFC
  9530). The service reads the body, recomputes its SHA-256 and refuses a mismatch, then hands the
  body to the route unchanged. It reads at most 24 MiB of a body, the largest the API accepts (a
  message with its images), and refuses a larger one with `413 PAYLOAD_TOO_LARGE` before checking
  the signature. The bytes of a body must keep coming: on every route of the network listener,
  `POST /v1/pair` included, a body that stops for 30 s, or takes more than 10 minutes in all, is
  refused with `408 DEADLINE_EXCEEDED` and its connection closed.
- Byte sequences (`Content-Digest`, `Signature`) are standard base64 with padding; the nonce and
  the key id are base64url without padding.
- The signature is ECDSA P-256 over the SHA-256 of the signature base, the raw `r‖s` of 64 bytes
  (RFC 9421 §3.3.4).
- The signature base is the one of RFC 9421 §2.5: one line per component in the order above, each
  `"<component>": <value>`, then `"@signature-params": ` and the inner list with its parameters;
  lines are joined by `\n`, without a final one.
- `created` is a Unix time in seconds; the service refuses a signature more than 120 s from its
  clock either way. `nonce` is 16 random bytes or more, base64url; the service refuses a nonce it
  has seen in the last 240 s, and records a nonce only once the signature verifies.
- `keyid` names a key of a person that is registered and not revoked; it gives the person. On
  `mtls`, it must be the key of the client certificate.
- The request that opens the stream (`GET /v1/stream`) is signed the same way; the stream belongs
  to the person who opened it. Revoking a key of a person, or removing the person, closes their
  open streams (`stream.Disconnect`); the app opens them again with a valid key, or is refused. On
  the network listener, a stream counts from before its key was looked up, so that a revocation
  landing between that look-up and the start of the stream still closes it.

Every refusal is `401 UNAUTHENTICATED`, whatever the reason, and the service logs the reason, never
the signature, the nonce or the body.

## The proof of the service

The app proves the service at the handshake in `mtls` (the pinned key) and through the `Hello` of
the stream in both modes: the request that opens the stream carries `Hubloo-Challenge`, 32 random
bytes base64url without padding, and `Hello.server_proof` is the signature (`r‖s`) by the signing
key over the SHA-256 of `"hubloo-hello-v1" ‖ the 32 bytes of the challenge ‖ the machine id`. A
challenge that does not decode to 32 bytes, or a request that carries the header twice, is refused
with `400 INVALID_ARGUMENT` before the upgrade. Without the header, the proof is empty. The app
drops a stream whose proof does not verify with the key it pinned.

## The people

- A person has a name: 1 to 32 characters among lowercase letters, digits, `-`, `_` and `.`, the
  first neither `-` nor `.`, so that `hubloo users remove` never reads it as a flag or a path,
  unique on the service (a name held by a pending code counts as taken).
- A person paired with a code without a name is named by the service as they pair, after the
  display name their app sends, the first name of its profile: in its compatibility form (NFKD)
  without its accents (`Hélène` gives `helene`, `Ｍａｘ` gives `max`), lowercased, each run of
  spaces inside it a `-`, without anything else a name cannot hold, nor `-`, `_` or `.` at either
  end, cut to 32 characters; or `person` when nothing is left, or when that is `default`. The first
  of that name, then that name followed by `-2`, `-3`… (`maxime`, `maxime-2`), that no person goes
  by and no pending code takes is theirs, the name cut to leave room for its suffix.
- The default user is the user of the socket, named `default`. It cannot be removed. The owner of
  a Mac who wants to reach its service from another device pairs with
  `hubloo pair --user default`.
- `hubloo users` lists the people: name, key ids, last request.
- `hubloo users remove <name>` revokes their keys, closes their streams, stops their running
  sessions, deletes their sessions as a deleted session is deleted
  (docs/conventions/persistence.md), then deletes the person and forgets all their keys, revoked
  ones included (`user.KeyRepository.DeleteAll`): any of them may pair again. Their conversations
  stay on the disk of the machine: before the person goes, the identifiers of all their
  conversations, of live and deleted sessions alike, join the conversations the default user has
  deleted, so that the import of the terminal never brings them in. Their row stays, marked
  removed, for the records that still name them (their events, their sessions until purged); no
  query finds them from then on, their name serves again, and a code made for them answers `401`.
  Their home of Remember stays on the disk too (remember.md).
- While its person exists, a key revoked with `DELETE /v1/keys/{key_id}` is never registered again,
  for anyone.

## Pairing

### The code

`hubloo pair` asks the service, over the socket, for a code without a name, that pairs a new person
the service names as they pair (The people), or gives the key back to the person who holds it
already; `hubloo pair <name>` one that pairs a new person named `<name>`; `hubloo pair --user <name>`
one that gives a key to an existing person. The command shows the code as text and as a QR code,
reminds the administrator that the people of a machine trust each other, waits until the code is
used, expires, is cancelled or burnt, says the name of the person it paired, and cancels it when
interrupted.

The code is `hubloo1:` followed by the base64url, without padding, of a `PairingCode` (protobuf):
the address (`HUBLOO_PUBLIC_URL`), the mode, the key id of the signing key of the service, the
identifier of the code and a secret of 32 random bytes. A code serves once and expires 10 minutes
after it is made. It lives in the memory of the service only: a restart forgets it. It is burnt
after 5 wrong proofs. At most 10 codes are pending at once. A code that is no longer pending stays
readable by `GET /v1/admin/pairings/{code_id}` for 10 minutes. The code is a secret: never logged.

### `POST /v1/pair`

Served on the network listener only, without a signature, and only while a code is pending; with
no code pending it answers `401`, as any request without a signature, without reading its body. It
reads at most 64 KiB of its body and answers `413 PAYLOAD_TOO_LARGE` beyond, without waiting for
the rest. It is limited to 10 requests a minute per client, beyond which it answers
`429 RESOURCE_EXHAUSTED`: the requests of the current minute count, and those of the minute before
in the share of it the last sixty seconds still cover. A client is the remote address in `mtls`,
the `CF-Connecting-IP` header that `cloudflared` sets in `cloudflare` (any process of the machine
could set it on the loopback listener too, but such a process administers the service anyway), and
all the addresses of an IPv6 /64 are one client. At most 4096 clients are counted in a minute: once
they are, a client not counted yet gets `429` until the minute ends. Its refusals, `401`, `413` and
`429`, close the connection: a client that declared a body gets them at once, without sending it.

1. The app connects to the address of the code and checks the key of the service: on `mtls`, the
   key of the TLS certificate must have the key id of the code, and the app presents a
   self-signed certificate of the key it is pairing; behind Cloudflare, it checks `Machine.keys`
   and the proof of the `Hello` after pairing, and forgets the machine if they fail.
2. It sends `PairRequest`: the identifier of the code, the public key of the person, the name of
   the device (for the logs of the service only), the display name, the first name of the profile
   of the app or nothing, and the proof, the HMAC-SHA256 by the secret of
   `"hubloo-pair-v1" ‖ code id ‖ key id of the service ‖ key id of the person`. The secret never
   travels.
3. The service checks the proof first, in constant time, and on `mtls` that the client certificate
   holds the key being paired: until both hold, every answer is `401`, so that nothing is learnt
   about the keys of the service without the secret. A valid proof consumes the code, whatever
   follows. The service then registers the key: for `--user`, to the person of the code; for a
   code with a name, to a new person of that name; for a code without a name, to the person who
   holds the key already, creating nobody, or else to a new person named after the display name.
   It answers `PairResponse`: the person and the machine. Behind Cloudflare, nothing proves at
   pairing that the app holds the private half of the key it pairs, so the holder of a code without
   a name can learn which person holds a public key they know, though not act for them: the people
   of a machine trust each other. A code consumed by a key the service then refuses reads `used`
   and names nobody (`GET /v1/admin/pairings/{code_id}`, a person without an id), which
   `hubloo pair` reports as a refusal.

## Errors of the routes

The standard error envelope with these statuses. Its code is the one of the domain error where there
is one (`KEY_EXISTS`, `LAST_KEY`, `USER_NOT_FOUND`…), otherwise the generic code shown; the app
reads the status.

| Route                                   | Case                                                                               | Answer                    |
| --------------------------------------- | ---------------------------------------------------------------------------------- | ------------------------- |
| `POST /v1/pair`                         | unknown, used, expired, cancelled or burnt code; wrong proof; certificate mismatch | `401 UNAUTHENTICATED`     |
| `POST /v1/pair`                         | more than 10 requests in the last minute from the client (an IPv6 /64 is one)      | `429 RESOURCE_EXHAUSTED`  |
| `POST /v1/pair`                         | a client not counted yet, once 4096 clients are counted in the current minute      | `429 RESOURCE_EXHAUSTED`  |
| `POST /v1/pair`                         | a body larger than 64 KiB                                                          | `413 PAYLOAD_TOO_LARGE`   |
| `POST /v1/pair`                         | public key not a P-256 SubjectPublicKeyInfo, after a valid proof                   | `400 INVALID_ARGUMENT`    |
| `POST /v1/pair`                         | key revoked, or held by another person with a named code, after a valid proof      | `409 ALREADY_EXISTS`      |
| `POST /v1/pair`                         | key already held by this person (`--user`)                                         | `200`, nothing changes    |
| `POST /v1/pair`                         | key already held by a person, with a code without a name                           | `200`, nothing created    |
| `POST /v1/keys`                         | wrong proof, or not a P-256 key                                                    | `400 INVALID_ARGUMENT`    |
| `POST /v1/keys`                         | key held by another person, or revoked                                             | `409 ALREADY_EXISTS`      |
| `POST /v1/keys`                         | key already held by this person                                                    | `200`, nothing changes    |
| `DELETE /v1/keys/{key_id}`              | not a key of this person                                                           | `404 NOT_FOUND`           |
| `DELETE /v1/keys/{key_id}`              | their last key                                                                     | `409 FAILED_PRECONDITION` |
| `POST /v1/admin/pairings`               | network off, or `HUBLOO_PUBLIC_URL` unset                                          | `409 FAILED_PRECONDITION` |
| `POST /v1/admin/pairings`               | name invalid                                                                       | `400 INVALID_ARGUMENT`    |
| `POST /v1/admin/pairings`               | new name taken                                                                     | `409 ALREADY_EXISTS`      |
| `POST /v1/admin/pairings`               | existing name unknown                                                              | `404 NOT_FOUND`           |
| `POST /v1/admin/pairings`               | 10 codes already pending                                                           | `429 RESOURCE_EXHAUSTED`  |
| `GET`, `DELETE /v1/admin/pairings/{id}` | unknown, or finished more than 10 minutes ago                                      | `404 NOT_FOUND`           |
| `DELETE /v1/admin/pairings/{id}`        | no longer pending                                                                  | `409 FAILED_PRECONDITION` |
| `DELETE /v1/admin/users/{user_id}`      | unknown                                                                            | `404 NOT_FOUND`           |
| `DELETE /v1/admin/users/{user_id}`      | the default user                                                                   | `409 FAILED_PRECONDITION` |
| `GET /v1/directories`                   | `path` not absolute or not clean; not a directory                                  | `400 INVALID_ARGUMENT`    |
| `GET /v1/directories`                   | missing                                                                            | `404 NOT_FOUND`           |
| `GET /v1/directories`                   | not readable by the account of the service                                         | `403 PERMISSION_DENIED`   |
| `/v1/history/…`                         | a request not marked local                                                         | `403 PERMISSION_DENIED`   |
| `GET /v1/sessions/{id}/assets/{id}`     | an asset of another person, or of no session                                       | `404 CARD_NOT_FOUND`      |
| `GET /v1/sessions/{id}/assets/{id}`     | an asset of a deleted session, until the purge: served to its owner alone          | `200`                     |
| `GET /v1/stream`                        | `Hubloo-Challenge` that does not decode to 32 bytes, or given twice                | `400 INVALID_ARGUMENT`    |
| `POST /v1/sessions`                     | secrets both sealed and in clear, a seal that does not open                        | `400 INVALID_ARGUMENT`    |
| `POST /v1/sessions`                     | secrets in clear on a request not marked local                                     | `400 INVALID_ARGUMENT`    |
| `POST /v1/sessions/{id}/messages`       | as `POST /v1/sessions`, for the settings it carries                                | `400 INVALID_ARGUMENT`    |
| `POST /v1/machine/tools/{name}/join`    | a code both sealed and in clear, or none, a seal that does not open                | `400 INVALID_ARGUMENT`    |
| `POST /v1/machine/tools/{name}/join`    | a code in clear on a request not marked local                                      | `400 INVALID_ARGUMENT`    |
| any route of the network listener       | a body larger than 24 MiB                                                          | `413 PAYLOAD_TOO_LARGE`   |
| any route of the network listener       | a body that stops coming for 30 s, or takes more than 10 minutes in all            | `408 DEADLINE_EXCEEDED`   |

## The routes of the socket only

`/v1/admin/…`, called by the command `hubloo`:

| Route                                 | What it does                                                  |
| ------------------------------------- | ------------------------------------------------------------- |
| `POST /v1/admin/pairings`             | makes a code, for a new person, named or not, or `--user`     |
| `GET /v1/admin/pairings/{code_id}`    | its state: pending, used (by whom), expired, cancelled, burnt |
| `DELETE /v1/admin/pairings/{code_id}` | cancels it                                                    |
| `GET /v1/admin/users`                 | the people and their keys                                     |
| `DELETE /v1/admin/users/{user_id}`    | removes a person                                              |

## Changing key

`GET /v1/keys` lists the keys of the person, revoked ones excluded. `POST /v1/keys` adds one,
signed with a key already registered, with a proof of possession of the new one: its signature
(`r‖s`) over the SHA-256 of `"hubloo-add-key-v1" ‖ machine id ‖ the id of the person ‖ its key id`
(the app keeps the id of the person from `PairResponse`). `DELETE /v1/keys/{key_id}` revokes one,
never the last, and closes the streams of the person. The app changes key by adding the new one on
every machine, then revoking the old one once all of them have the new one.

## Sealed secrets

The secrets of the settings of a session (`SessionSettings.env`, `.credentials`,
`.claude_settings_json`) leave the app sealed for the sealing key of the service:
`SessionSettings.sealed_secrets` is the HPKE (RFC 9180, base mode) seal of a `SessionSecrets`
(protobuf), with the suite DHKEM(P-256, HKDF-SHA256) / HKDF-SHA256 / AES-256-GCM (ids `0x0010`,
`0x0001`, `0x0002`; `hpke.DHKEM(ecdh.P256())`, `hpke.HKDFSHA256()`, `hpke.AES256GCM()` in Go,
`HPKE.Ciphersuite.P256_SHA256_AES_GCM_256` in CryptoKit), the info `"hubloo-session-secrets-v1"`
and no additional data; the bytes are the encapsulated key (65 bytes) followed by the ciphertext.

- **The app** seals whenever the machine gives `Machine.keys`, on the socket too, and only after
  checking that the key id of `signing_public_key` is the one it pinned (for the machine of its own
  socket, the one it read first) and that `sealing_key_signature` verifies. If a check fails, it
  sends no secrets and tells the user. It sends secrets in clear only to a service without
  `Machine.keys`, over the socket.
- **The service** opens them and keeps the secrets as before. A request that carries both sealed
  secrets and secrets in clear is refused (`400 INVALID_ARGUMENT`), and so are secrets that do not
  open. The network listener refuses secrets in clear (`400 INVALID_ARGUMENT`); the socket accepts
  them, for an older app.

The pairing code of a tool per user, which joins a person to their server of Remember on a machine
(remember.md), is a secret too: `JoinToolRequest.sealed_code` is the seal of the UTF-8 text of the
code with the same suite and the info `"hubloo-tool-code-v1"`, under the same rules. The service
opens it, gives it to the tool on its input, and keeps it nowhere.

## The history of the terminal

The import of the history of the terminal is the business of the default user alone: it runs for
the default user only, whatever the settings of another person say, and `/v1/history/settings` and
`/v1/history/progress` answer `403 PERMISSION_DENIED` to a request not marked local. The app offers
it for its own Mac only. The import skips a conversation any session of the service already holds,
whoever owns it: a session one person runs never arrives in the import of another.

## Directories

`GET /v1/directories?path=<absolute path>` lists the directories inside a directory of the machine,
for the app to browse the disk of a remote machine: `path` absolute and clean, or empty for the
home of the account of the service. It answers the path listed and its directories sorted by name,
hiding the names that start with `.`, and following the symbolic links that point to a directory.
It is signed like every route; its errors are in the table above.

## A Mac without a screen

- The release makes, beside the disk image, an archive of the service alone (`hubloo`,
  `hubloo-runner`, signed with the Developer ID and notarized), signed with the EdDSA key of the
  Sparkle feed, and its own feed, in the same bucket (docs/release.md). The URL of that feed and
  the public EdDSA key are compiled into `hubloo` at build time.
- `hubloo install [--network mtls|cloudflare] [--address …] [--public-url …]` puts the binaries in
  `~/.local/opt/hubloo`, writes the LaunchAgent of the account (it runs in the graphical session
  the Mac keeps open) with the configuration of the network, starts it and waits until it listens.
  Its label is `com.hubloo.service`, the one the app registers for its own service: `hubloo install`
  refuses to run where the app has registered it, unless `--force`, which replaces it until the app
  registers it again. `hubloo uninstall` removes both, keeps the data, and leaves alone a service
  the app registered.
- `hubloo update` reads the feed of the archive, checks its EdDSA signature and the code signature
  of the binaries, replaces them and restarts the service, its job kept loaded; the sessions resume
  as after any restart. It puts back the binaries it replaced when the new service does not listen,
  and starts an installed service that does not run.
- `hubloo doctor` reports the network the LaunchAgent gives the service, whether its port listens,
  the certificate of `mtls`, and whether `cloudflared` runs in `cloudflare`.
- Claude Code is a prerequisite of the machine. The keychain of a Mac reached over SSH is locked:
  the API key comes from the settings the app sends with each session.

## Shared pieces

- `pkg/kit/p256` parses public keys, computes key ids, signs and verifies `r‖s` signatures.
- `testdata/remote-vectors.json` holds test vectors of everything above: signed requests and their
  signature bases (one with a percent-encoded query), a pairing code and its proof, the proof of a
  `Hello`, the signature of the sealing key, the proof of a new key, and secrets sealed for a known
  sealing key. The service and the app each test against them, so that both sides agree byte for
  byte. ECDSA signatures are randomized: a test checks that they verify, not that they are equal.
