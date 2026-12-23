# Packaging decisions and upstream limitations

## Pinned runtime

Orbit 0.6.0: commit `0b1a26e`, Apache-2.0. The image copies the `orbit` binary
from upstream's release image `ghcr.io/coollabsio/orbit:0.6.0`, pinned by its
multi-arch index digest `sha256:901024f5…b129f9` (full value in the Dockerfile).
Both the amd64 and arm64 images in that index carry the label
`org.opencontainers.image.revision=0b1a26ec…`, the commit the `v0.6.0` tag
points at.
Orbit 0.2.1 (commit `fe9dce7b155169cd02461d939dd0d6d8f9e50283`) was the pin
for the Cloudron verification below. From 0.6.0 upstream rewrote the server in
Go; the binary remains a single static executable with the web app embedded, so
it runs on the Ubuntu-based `cloudron/base:6.0.2` image, also pinned by digest.
No upstream source is patched.

Packaging started on 0.2.0. Upstream published 0.2.1 on 2026-11-06 at 22:08 UTC
(23 commits later), so the pin moved before the first release. For the package
the relevant change is the content security policy, which now allows `blob:`
and Vimeo frames and `https:` media.

The package is x86-64 only: the catalog workflow builds `linux/amd64`.
Upstream publishes arm64 as well, and a local arm64 build of the Dockerfile
succeeded, but it has not been run or tested.

## Production mode behind Cloudron's proxy

In production Orbit requires a public origin, an app key and a list of trusted
proxies. It answers 400 `https_required` to any request a trusted proxy has not
marked as HTTPS, and refuses to start on an `ORBIT_*` variable it does not
know. Upstream's docs warn against trusting `0.0.0.0/0` or `::/0`.

Cloudron's proxy connects from the container's default gateway, and its health
checker sends no `X-Forwarded-Proto`. So Orbit listens on `127.0.0.1:8080` and
trusts only `127.0.0.1/32`, and nginx in the container listens on 8000
(`httpPort`) and:

- sets `X-Forwarded-Proto: https` on every request; Cloudron serves the app
  only over HTTPS;
- takes the client address from `X-Forwarded-For` only when the request comes
  from the default gateway, which `start.sh` reads from `/proc/net/route`
  (falling back to `172.18.0.1` with a log warning). Clients cannot forge their
  address, and other containers are seen as their own;
- streams uploads and downloads, leaves size limits to Orbit
  (`ORBIT_UPLOAD_MAX_*`, 25 MiB per file by default), and keeps WebSockets open
  for up to an hour.

Orbit refuses an upload that is too large or not allowed as soon as it knows,
answers and closes the connection without reading the rest of the body. nginx,
still sending the body, then gets a broken pipe and answers 502 instead of
passing Orbit's answer on (log: `writev() failed (32: Broken pipe) while
sending request to upstream`). curl straight to Orbit gets the answer because
it stops sending when the answer arrives. On Cloudron a 30 MiB chat upload got
502; with `proxy_request_buffering on` it got Orbit's 413 in two of three tries,
so buffering does not fix it and stays off. Nothing is stored either way, and
Orbit's chat composer shows only "Upload failed." for any refused upload, so
people see the same message.

The manifest's health check, `/health/ready`, answers 200 without signing in
once Orbit reports all its readiness checks ready.

On every start Orbit's MCP server logs a warning that an allowed origin without
a port matches any port, and that a future release will match only the
scheme's default port. Cloudron origins are always HTTPS on the default port,
so the future behaviour matches too; no change is needed.

## App key and secrets

Orbit encrypts the SMTP password and sign-in provider secrets it stores with
the app key. `start.sh` creates the key on first start
(`openssl rand -base64 32`) in `/app/data/secrets/app-key` (file 0600,
directory 0700), reuses it after that, and refuses to start if the file does
not hold base64 of 32 bytes. Cloudron backups include it; a restore without it
would leave those secrets unreadable.

## SQLite, not PostgreSQL

Upstream supports SQLite and PostgreSQL. PostgreSQL needs a database created
from `template0` with the `C.UTF-8` locale and the `unaccent` extension; whether
Cloudron's `postgresql` addon can provide that was not checked. The package
uses SQLite in WAL mode, declared as a Cloudron `localstorage` SQLite path so
backups take a consistent copy. That suits the small teams this testing release
is for. Full-text search uses SQLite FTS5 tables (`page_search`,
`chat_search`).

## Email

Orbit reads SMTP settings only from its own **Admin → Email** page, where they
are stored encrypted in the database; it has no environment configuration
([coollabsio/orbit#66](https://github.com/coollabsio/orbit/issues/66), open on
2026-11-06). So the package cannot configure Cloudron's mail relay itself.
`orbit-mail-settings` prints the relay's host, port, user, password and sender
for that page. A clone, or a change to the app's mail settings in Cloudron,
gets new relay credentials, so they must be entered again. Until then a clone
keeps sending with the original app's relay user and sender address.

Orbit's **Mail** section is not email support. In 0.2.1 the sidebar shows it as
"Coming soon" and upstream's README describes it as in progress with mock data.

## Sign-in

Orbit 0.4.0 added sign-in with an OpenID Connect provider, configured only
through `ORBIT_OIDC_ISSUER`, `ORBIT_OIDC_CLIENT_ID`, `ORBIT_OIDC_CLIENT_SECRET`
and `ORBIT_OIDC_DISPLAY_NAME`. From package 0.1.3 the manifest requests
Cloudron's `oidc` addon with `loginRedirectUri`
`/api/v1/auth/providers/oidc/callback`, and `orbit_export_env` in
`lib/orbit-env.sh` maps `CLOUDRON_OIDC_ISSUER`, `CLOUDRON_OIDC_CLIENT_ID`,
`CLOUDRON_OIDC_CLIENT_SECRET` and `CLOUDRON_OIDC_PROVIDER_NAME` to those
settings, only when issuer, client ID and secret are all present, because
Orbit refuses partial settings. They are package-owned and not accepted in
`/app/data/orbit.env`. `start.sh` and `bin/orbit` both use the function, so
the CLI matches the server.

`CLOUDRON_OIDC_PROVIDER_NAME` is the Cloudron's own name (its branding), not
"Cloudron", so the button reads "Continue with" that name. Orbit refuses to
start with a display name over 50 characters
(`crates/platform/src/config/instance.rs`), so a longer name falls back to
`Cloudron`.

How a first SSO sign-in finds an account (checked on Cloudron, see below):

- Cloudron's issuer is `https://my.<domain>/openid` with no trailing slash and
  matches its discovery document, and Cloudron reports the email as verified.
- Accounts are keyed by issuer and `sub`. A first sign-in matches an Orbit
  account by email only when Orbit has confirmed that account's email: through
  an emailed link, or an admin's **Manage → Change email**. An account
  created from a **Generate link** invitation has not, and Orbit answers "Email
  not confirmed": the person signs in with their password and connects the
  provider in **Account → Security**.
- When the matching account has a password, Orbit asks for it once to connect
  the provider. Later sign-ins go straight through.
- With registration closed (the default), a Cloudron user without an Orbit
  account gets "Registration closed". With open registration, upstream creates
  an account without a password (not tested here).

The manifest sets `optionalSso`, so the admin chooses at install whether the
app uses Cloudron user management. Cloudron records that choice as the app's
`sso` flag, which cannot change later
([addons](https://docs.cloudron.io/packaging/addons)), and injects the
`CLOUDRON_OIDC_*` variables only when it is on. An app installed from 0.1.2 or
earlier has `sso: false` (those manifests had no auth addon), so after updating
to 0.1.3 it gets no OIDC variables. The package then sets no `ORBIT_OIDC_*`
settings and Orbit offers password and passkey sign-in as before. Without
`optionalSso`, Cloudron ignores `cloudron install --no-sso` and always turns
SSO on. To move an existing installation to SSO, install a new instance with
SSO and use Cloudron's **Import backup** with a backup of the old one at the
same package version ([backups](https://docs.cloudron.io/backups)); this route
was not tested here.

Password and passkey sign-in do not depend on these settings. Google and
GitHub sign-in can still be added in **Admin → Sign-in providers**.

On first start Orbit prints a one-time setup link in the log. Whoever opens it
first becomes the root user, so it is treated as a password.
`orbit-setup-link` runs `orbit-offline setup-token rotate` for a fresh link.
After setup that command fails by design ("session or token is invalid or
expired"); the wrapper then points to `orbit-offline recovery-link --email`,
which prints a one-time link to set a new password for an account.

## Command-line wrappers

`bin/orbit` runs the upstream CLI as the `cloudron` user with the same
environment as the server (`lib/orbit-env.sh`). Commands that need the SQLite
database to themselves (`root`, `recovery-link`, `setup-token`) run through
`orbit-offline`, which stops the server under supervisord, runs the command and
starts the server again, also when the command fails.

`/app/data/orbit.env` takes only upload limits, job concurrency and rate
limits. Lines are read literally, without shell evaluation; other `ORBIT_*`
names are skipped with a log warning, so a typo cannot stop the app and an
override cannot change paths, origin, proxy trust or the key. Orbit's hosted
mode (`ORBIT_CLOUD`) and billing stay off.

## Local verification

On 2026-11-06 the image was built for `linux/amd64` and run under emulation on
an arm64 Mac, behind a Caddy proxy with an internal TLS certificate, with the
same `CLOUDRON_*` variables Cloudron sets:

- `/health/ready` answered 200 with every check ready; supervisord ran Orbit
  and nginx; Orbit's security headers were present.
- First run: the setup link from the log created the root account and a
  workspace. Tasks, docs and chat worked in the browser.
- Fresh install: the app key was created once and reused across restarts.
  SIGTERM stopped nginx and Orbit cleanly in about 2 seconds.
- Mail through a local SMTP relay that requires authentication, set up from
  `orbit-mail-settings` values with encryption "None (local relay only)": the
  first test email, sent seconds after the relay started, got a 502; the retry
  and later tests were delivered, including after a restart (the stored
  password still decrypted) and after the 0.2.1 upgrade.
- Upgrade: a 0.2.0 data directory started under 0.2.1 healthy, with all
  demo tasks present.
- Database copy: a `.dump` of the 0.2.0 database restored with
  `PRAGMA integrity_check` ok and FTS5 integrity checks passing, and dumped
  identically (156,338 bytes, 77 migrations).
- `orbit-offline root show` and `orbit-offline recovery-link --email` worked;
  `orbit-setup-link` gave a link on a fresh install and failed as expected
  after setup.
- Memory, idle with a small demo workspace and under emulation: Orbit's
  resident memory was about 54 MiB and each container used 104–138 MiB,
  against the 1 GiB limit. Load was not measured.

The browser console showed upstream content security policy reports: an inline
`data:` font blocked on **Admin → Email** in 0.2.1, and in 0.2.0 an inline style
and a 404 for `view-preferences`. Other console errors on some settings pages,
besides the test proxy's untrusted certificate, were not investigated. Pages
rendered and worked.

### 0.3.0 to 0.4.1 upgrade (package 0.1.2)

On 2026-11-21 the build host had no amd64 emulation, so the package files were
run unchanged on an arm64 Ubuntu 24.04 image (the release of `cloudron/base`
6) with the `cloudron` user and `gosu` added, once with the Orbit 0.3.0 binary
and once with 0.4.1, both from the pinned upstream digests. The amd64 build
itself is checked by the catalog workflow's no-push PR build.

- Fresh install on 0.4.1: the app key was created, `orbit config check`
  passed, the setup link was printed and `/health/ready` answered 200 with all
  checks ready.
- Upgrade: on 0.3.0, setup through the API created the root account, a
  workspace, a project, a task and a page (92 migrations). The 0.4.1 image
  started on that data directory and applied 22 more migrations (114). The
  task, the page and the existing browser session were intact, the app key was
  reused and `PRAGMA integrity_check` returned ok. `orbit-offline root show`
  and a restart worked.
- Orbit takes a pre-migration snapshot only when a pending migration is
  destructive (`crates/platform/src/db/migrate.rs`). None of the 0.4.x
  migrations is, so `/app/data/backups/pre-migration` gained no new snapshot.
  Cloudron's own backup before the update covers this.
- Memory at idle: about 34 MiB per container.

### 0.4.1 to 0.6.0 upgrade (package 0.1.4)

On 2026-12-23 the package files were run unchanged on an arm64 Ubuntu 24.04
image with the `cloudron` user and `gosu` added, once with the pinned Orbit
0.4.1 binary and once with the pinned Orbit 0.6.0 Go binary. The amd64 build on
`cloudron/base:6.0.2` (including removing the base image's unused Redis apt
source whose upstream signing key rotated) is checked by the catalog workflow's
no-push PR build.

- Fresh install on 0.6.0 with `CLOUDRON_OIDC_*` variables: `start.sh` created
  the app key, `orbit config check` reported `configuration is valid`,
  `/health/ready` answered 200 with all checks ready, `/api/v1/auth/options`
  reported `"providers":["oidc"]`, `"oidc_name":"Test Cloudron"` and
  `"version":"0.6.0"`, and `orbit-setup-link` rotated a setup link.
- Upgrade from 0.4.1 to 0.6.0 on the same `/app/data` directory: the app key
  SHA-256 was unchanged, `orbit-offline migrate status` reported
  `database schema is current`, `PRAGMA integrity_check` returned `ok`,
  `/health/ready` answered 200 with all checks ready, `/api/v1/auth/options`
  without OIDC reported `"providers":[]` and `"version":"0.6.0"`, and both
  `nginx` and `orbit` ran cleanly under `supervisord` through SIGTERM shutdown.

## Cloudron verification

These results cover Orbit 0.2.1 (package 0.1.0), not 0.3.0 or 0.4.1. On 2026-11-07 the package from commit `77821a1` was installed as a disposable
app on a Cloudron 10.1.6 server (x86-64, Docker 29.6.2) with Cloudron CLI 9.0.4,
built on the server (image ID `sha256:00c2e2cc…0cf229f` after the update test;
Orbit binary from the upstream digest above). Two accounts were used: the root
user and an invited member.

- TLS was valid over HTTP/2 and `/health/ready` answered 200. On first install
  one health check got 502 while Orbit was still starting.
- `orbit-setup-link` gave a link that created the root account; a workspace
  and project followed.
- Client addresses: Orbit's login rate-limit record and Cloudron's nginx log
  both showed the browser's public address.
- WebSockets: a chat message from one user appeared live for the other after
  87 ms, after 330 seconds idle (784 ms) and in reverse (785 ms); the sockets
  stayed open. In a doc, each user's typing appeared for the other within
  35 ms over the collaboration socket and was saved after a reload.
- Uploads: a 20 MiB chat file attached (201). A 30 MiB file was refused with
  502, as described under production mode above.
- Mail through the Cloudron relay with `orbit-mail-settings` values: test
  email, an invitation (accepted by the second user) and a password reset link
  were delivered to a Cloudron mailbox.
- MCP over OAuth, with a scripted public client on a loopback callback:
  discovery, 401 with resource metadata, dynamic registration, consent for one
  workspace and all projects, S256 PKCE code exchange (15-minute access token
  and a refresh token), `initialize` (orbit 0.2.1, protocol 2025-11-25),
  `tools/list` and `list_projects` worked; after the refresh token was revoked
  the access token got 401.
- Restart: the browser session, a doc and the SMTP settings survived; a test
  email was delivered.
- Backup and clone: after a Cloudron backup, a clone on a new location was
  healthy, accepted the password set before the backup, had the doc, and
  decrypted the stored SMTP password (its test email was delivered). After its
  own `orbit-mail-settings` values were entered, its test email was delivered
  from its own address.
- Update: `cloudron update` rebuilt the image, took Cloudron's pre-update
  backup, stopped Orbit and nginx cleanly and started healthy; the session,
  doc and SMTP settings were intact. The Orbit version did not change, so no
  migration ran. `/app/data/backups/pre-migration` holds the 20 KB snapshot
  Orbit made before migration 0066 on first start.
- Memory at idle: 30–31 MiB per container (`docker stats`) and 54 MiB resident
  for Orbit, against the 1 GiB limit. `/app/data` was 22 MiB, mostly the test
  upload.
- The `data:` font content security policy report appeared on every page,
  not only **Admin → Email**.

Published 0.1.0: after the catalog workflow ran, the same server installed it
with `cloudron install --versions-url` from the catalog URL. It pulled
`ghcr.io/marcusquinn/cloudron-orbit-app@sha256:2e3de9a6…6cb7a0` (anonymous
pull works), created the app key, printed the setup link and answered 200 on
`/health/ready` and `/`. The digest's provenance verified against the reusable
workflow at the pinned aidevops commit and source commit `6f94e7f`. The app was
then uninstalled.

### Single sign-on (package 0.1.3, Orbit 0.4.1)

On 2026-11-21 the package from PR #29 was installed from source as a
disposable app on the same Cloudron 10.1.6 server, which built it. A scripted
browser used the Cloudron login page and Orbit's API, with a root user, one
Cloudron user who had an Orbit account and one who did not.

- The addon provided issuer, client ID, secret and provider name. Orbit
  started with them, `/api/v1/auth/options` listed the `oidc` provider with the
  Cloudron's name, and the sign-in page showed "Continue with" that name.
- The issuer matched the discovery document's `issuer` exactly; the token
  endpoint accepted `client_secret_basic`.
- With registration closed, the Cloudron user without an Orbit account was
  returned to Orbit with "Registration closed" and no account was created.
- The Cloudron user whose Orbit account came from a **Generate link**
  invitation got "Email not confirmed". After the root user confirmed the
  email through **Manage → Change email** (changed and changed back), the next
  SSO sign-in asked for the account's password once and linked the provider.
  `/api/v1/me` showed the same account with the provider connected.
- Later SSO sign-ins went straight in, as did password sign-in for the root
  user and the member, after a restart and after a Cloudron backup and restore
  in place.
- Updates from 0.1.2: `cloudron update` was refused by the server ("App
  update is blocked due to expired subscription"), so no update was run. A
  0.1.2 install from the published catalog had `sso: false` in the Cloudron
  API. A NetBird app on the same server with the `oidc` addon and
  `sso: false` had no `CLOUDRON_OIDC_*` variables, so Cloudron does not
  provision the client for such an app.
- Without `optionalSso`, `cloudron install --no-sso` of this package still
  gave `sso: true` and nine `CLOUDRON_OIDC_*` variables. With `optionalSso`,
  it gave `sso: false` and none: the same state as an updated 0.1.2 app. That
  app started healthy, `/api/v1/auth/options` listed no providers,
  `orbit config check` passed with no `ORBIT_OIDC_*` settings, and setup, an
  invitation, root password sign-in and the admin email change worked.
- Final package (with `optionalSso`, default install so `sso: true`): the
  whole flow above passed again: provider offered, stranger refused, member
  linked after the email confirmation and password, a second SSO sign-in
  straight in, and password sign-in for both users. The root user registered
  a passkey (Chromium virtual authenticator), signed out and signed in with it.
- Not checked: open registration, a real `cloudron update` from 0.1.2 and the
  **Import backup** route to SSO.

The apps and the Cloudron test users were then removed.

Not checked: arm64, memory under load from several people, an update across
Orbit versions on Cloudron (0.2.0 to 0.2.1 was checked only locally), and an
MCP client app such as Claude Code. The checklist is in
[PUBLISHING.md](PUBLISHING.md); record later results here.
