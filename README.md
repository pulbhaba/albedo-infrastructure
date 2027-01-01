# Albedo Infrastructure

This repository contains the shared Docker Compose setup for Albedo services.
`docker-compose.yml` is the local development stack built from sibling source
checkouts. `docker-compose.prod.yml` is the production home-server stack built
from versioned GitHub Release artifacts. Neither stack provisions AWS
infrastructure.

## Services

- **MySQL** (`mysql`, container `albedo-mysql`): Shared database server for the
  local stack. Auth data uses the `auth` schema and novel metadata uses the
  separate `novels` schema.
- **Auth API** (`auth-api`): Java Spring Boot authentication service, built
  from `../backend/albedo-auth` (a pinned eXplosion release plus Albedo's
  configuration).
- **Novels API** (`novels-api`): Local FastAPI server built from
  `../backend/novels`.
- **Frontend** (`frontend`): Vue development server served from
  `../frontend`, serving the UI on port 8081 and proxying API requests to the
  auth and novels containers.

## Production home-server stack

The production stack lives in this repository and does not need the auth,
novels, or frontend source checkouts. Each image downloads a pinned release
artifact from a public GitHub Release and verifies its published SHA-256
checksum during the image build. The auth image also runs `apk upgrade` on its
Alpine runtime base, so rebuilding it picks up published OS security fixes.

### Release artifact contract

| Service | Compose variable | Release asset |
| --- | --- | --- |
| Auth API | `AUTH_VERSION` | `albedo-auth-<version>.tar.gz` (then `explosion-<tag>.jar`) |
| Novels API | `NOVELS_VERSION` | `albedo_novel_service-<version-without-v>-py3-none-any.whl` |
| Frontend | `FRONTEND_VERSION` | `albedo-fe-<version>.tar.gz` |

The release tag is the version value, for example `v0.1.0`. The auth service
is [eXplosion](https://github.com/pulbhaba/eXplosion), a generic identity
provider; `AUTH_VERSION` names an
[albedo-auth](https://github.com/pulbhaba/albedo-auth) release, which holds
Albedo's configuration (the `albedo` profile) and pins the eXplosion release
it runs on. The image build verifies both downloads. The versions are
independent so one service can be upgraded without rebuilding the others.
Novels releases also publish a Lambda ZIP for AWS deployments; the home-server
stack uses the installable wheel with its `local` extra.

### First deployment

1. Copy the production environment example and edit every required value:

   ```bash
   cp .env.production.example .env.production
   ```

2. Set `AUTH_VERSION`, `NOVELS_VERSION`, and `FRONTEND_VERSION` to the desired
   published release tags.
3. Replace `MYSQL_ROOT_PASSWORD`, `APP_AUTH_CLIENT_SECRET`, `ENCRYPT_SECRET`,
   `ENCRYPT_SALT`, and `APP_AUTH_MFA_ENCRYPTION_KEY` with strong values (see
   [MFA encryption key](#mfa-encryption-key)). The environment file is ignored by Git and must not be committed.
   Compose embeds the MySQL password directly in `NOVELS_DB_URL`, so choose a
   URL-safe password using letters, digits, `-`, `_`, `.`, or `~`.
4. Create the JWT signing key outside this repository and set
   `AUTH_JWT_SIGNING_KEY_PATH` to its absolute path (see
   [JWT signing key](#jwt-signing-key)):

   ```bash
   openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out jwt-signing-key.pem
   chmod 600 jwt-signing-key.pem
   ```

5. Set `AUTH_ISSUER` and `APP_AUTH_CLIENT_REDIRECT_URI` to the externally
   reachable auth origin for the home server. For example, if the server is
   reached at `albedo.home` and `AUTH_HOST_PORT=8081`, use
   `AUTH_ISSUER=http://albedo.home:8081` and
   `APP_AUTH_CLIENT_REDIRECT_URI=http://albedo.home:8081/login/oauth2/code/albedo-client`.
6. Build and start the stack:

   ```bash
   docker compose -f docker-compose.prod.yml --env-file .env.production up --build -d
   ```

The default published ports are:

- `FRONTEND_HOST_PORT=8080`: nginx serving the Vue production bundle and
  proxying relative web API paths.
- `AUTH_HOST_PORT=8081`: direct auth service origin used by mobile PKCE clients
  and hosted login.
- `NOVELS_HOST_PORT=8000`: direct novels API origin used by mobile clients.

The frontend nginx container proxies browser API calls under the `/api` prefix,
following the contract in `docs/api-proxy.md` of `albedo-fe`. It strips the
prefix and keeps the query string:

| Browser path | Upstream | Upstream path |
| --- | --- | --- |
| `/api/oauth2/...`, `/api/public/...`, `/api/user/...`, `/api/admin/...` | `auth-api:8080` | path without `/api` |
| `/api/novels...`, `/api/library...`, `/api/manuscripts...`, `/api/genres...`, `/api/moderation...`, `/api/covers...` | `novels-api:8000` | path without `/api`; request bodies up to 3 MiB |
| any other `/api/...` | none | `404` |
| `/healthz` | nginx | `200 ok` |
| everything else | SPA | file or `index.html` |

The first segment after `/api/` must match exactly, so `/api/novelsx` and
`/api/user-foo` return 404. Nginx keeps its 1 MiB default body limit except on
novels routes, which allow 3 MiB for raw cover image uploads (capped at 2 MiB
by the service) and long chapter text. Novels response headers such as the
cover images' `Cache-Control`, `Content-Security-Policy`,
`X-Content-Type-Options`, and `Cross-Origin-Resource-Policy` pass through
unchanged. No unprefixed API path is proxied: page routes such
as `/library`, `/novels/<id>`, and `/admin/requests` always load the app on
reload. `/actuator` and `/login` are not proxied. Native clients and the auth
service's hosted login, authorize, and redirect flows use the direct auth
origin (`AUTH_HOST_PORT`) and novels origin (`NOVELS_HOST_PORT`), so they need
no routes on the frontend origin. Keeping the frontend and auth on separate
origins also preserves the SPA `/login` route and the auth service's hosted
`/login` form.

Frontend releases older than the `/api` prefix change call unprefixed paths, so
upgrade this nginx configuration together with a frontend release that uses
the prefix.

### Trusted proxy and client addresses

Auth rate-limits sign-in, registration, and password-reset requests per client
address. Behind nginx, auth would otherwise see every browser as the nginx
container, so all browsers would share one rate-limit window. Auth reads
`X-Forwarded-For` and `X-Forwarded-Proto` only when the immediate peer matches
`APP_AUTH_TRUSTED_PROXIES`, a Java regular expression matched against the whole
peer address (see the auth README).

- The Compose default network uses the fixed subnet `172.30.0.0/24`, and the
  frontend nginx container has the fixed address `172.30.0.10`.
- `auth-api` sets `APP_AUTH_TRUSTED_PROXIES` to `172\.30\.0\.10`, which matches
  only that address. Nginx appends the address it received the request from to
  `X-Forwarded-For`, so auth uses the browser's address as nginx saw it, and a
  forged `X-Forwarded-For` value sent by the browser is ignored.
- Only the nginx address is trusted, not the subnet. Requests to the published
  auth port (`AUTH_HOST_PORT`) can reach auth from the network's gateway
  address (`172.30.0.1` when Docker's userland proxy forwards them); trusting
  the subnet would let any direct client choose its own address with
  `X-Forwarded-For`. Direct requests are never trusted, so auth uses their peer
  address. With the userland proxy, every direct client has the gateway
  address and those clients share one rate-limit window.
- `AUTH_HOST_PORT` stays published on all interfaces because mobile PKCE
  clients, hosted login, and the `AUTH_ISSUER` origin use the auth service
  directly.

If `172.30.0.0/24` collides with another network on the host, choose a free
private subnet and change three values in `docker-compose.prod.yml` together:
the `default` network `subnet`, the frontend `ipv4_address`, and
`APP_AUTH_TRUSTED_PROXIES` (escape each dot with a backslash). Then recreate the
stack with `docker compose -f docker-compose.prod.yml --env-file
.env.production up -d`; Compose recreates the network, which requires stopping
the containers attached to it.

Auth reads `APP_AUTH_TRUSTED_PROXIES` from `v0.2.0`. Release `v0.1.0` ignores
it and sees every browser request as coming from nginx.

Auth ignores `X-Forwarded-Host` and `X-Forwarded-Port`. A request a trusted
proxy forwards as HTTPS keeps the host name of its `Host` header and gets port
443, or, from auth `v0.5.1`, the port of `AUTH_ISSUER` when that is an `https`
URL with an explicit port. A TLS proxy that publishes auth on another port (for
example `https://<host>:8443`) therefore needs `v0.5.1` or later; earlier
releases redirect the hosted login to port 443.

### JWT signing key

Auth signs access tokens with an RSA private key, and novels-api verifies them
through `/oauth2/jwks`. The key is a required production secret: the `prod`
profile never generates one, so auth-api fails to start when the key is
missing or invalid. A new key invalidates every access token issued before it.

- Generate an unencrypted PKCS#8 PEM key of at least 2048 bits with the
  `openssl genpkey` command above. Convert an older PKCS#1 key
  (`BEGIN RSA PRIVATE KEY`) with
  `openssl pkcs8 -topk8 -nocrypt -in old.pem -out jwt-signing-key.pem`.
- Keep the file outside this repository with mode `600`, owned by the user
  that runs Docker, and back it up with the other deployment secrets.
- Compose declares it as the `auth_jwt_signing_key` secret from
  `AUTH_JWT_SIGNING_KEY_PATH`. The file is bind-mounted read-only at
  `/run/secrets/auth_jwt_signing_key`, and auth-api reads it through
  `AUTH_JWT_RSA_PRIVATE_KEY_FILE`. The auth image runs as `root`, so mode `600`
  on the host is readable inside the container. If you run the container as a
  non-root user, make the file readable by that user's UID instead.
- Compose also sets `AUTH_JWT_GENERATE_IF_MISSING=false`, so auth-api never
  generates a replacement key, even if `SPRING_PROFILES_ACTIVE` is overridden.
- This stack needs auth `v0.2.0` or later. Release `v0.1.0` signed with the
  HS256 secret `APP_AUTH_JWT_SIGNING_KEY`, which Compose no longer passes; see
  [Upgrading from v0.1.0 to v0.2.0](#upgrading-from-v010-to-v020).

To rotate the key:

1. Generate a new key file and keep the old one.
2. Point `AUTH_JWT_SIGNING_KEY_PATH` at the new key and mount the old key as
   the previous key with an untracked override file, for example
   `docker-compose.rotation.yml` next to `.env.production`:

   ```yaml
   services:
     auth-api:
       environment:
         AUTH_JWT_PREVIOUS_RSA_KEY_FILE: /run/secrets/auth_jwt_previous_signing_key
       secrets:
         - auth_jwt_previous_signing_key
   secrets:
     auth_jwt_previous_signing_key:
       file: /absolute/path/to/old-jwt-signing-key.pem
   ```

   ```bash
   docker compose -f docker-compose.prod.yml -f docker-compose.rotation.yml \
     --env-file .env.production up -d auth-api
   ```

   New tokens are signed with the new key, and `/oauth2/jwks` publishes both
   public keys, so tokens signed by the old key keep verifying. The previous
   key never signs.
3. After the access-token lifetime (one hour by default) plus the novels-api
   JWKS cache time, recreate auth-api without the override file:
   `docker compose -f docker-compose.prod.yml --env-file .env.production up -d auth-api`.

### MFA encryption key

Auth encrypts each user's TOTP secret at rest with `APP_AUTH_MFA_ENCRYPTION_KEY`,
a required production secret: Compose refuses to start without it.

- Generate it once: `openssl rand -base64 32` (Base64 of 32 random bytes), and
  put it in `.env.production`.
- Keep it stable and back it up with `.env.production` and the JWT signing
  key. Losing or changing it makes every enrolled user's MFA unusable, and
  there is no rotation procedure yet; do not change it on a live database.
- Never override `SPRING_PROFILES_ACTIVE` to `dev` in production: the dev
  profile accepts a blank key and falls back to a publicly known one.
- `APP_AUTH_MFA_ISSUER` (optional, default `Albedo`) is the label authenticator
  apps show.
- The hosted MFA page `/login/mfa` is served by auth like `/login`, so clients
  reach it on the auth origin (`AUTH_ISSUER`); the frontend nginx does not
  proxy `/login` paths.

### Frontend runtime configuration

The production frontend image imports the prebuilt static release archive and
writes `/usr/share/nginx/html/config.js` during the image build. Compose passes
these build arguments from the environment:

- `APP_AUTH_CLIENT_ID` and `APP_AUTH_CLIENT_SECRET` become the browser runtime
  OAuth client settings.
- `VUE_AUTH_API_URL` and `VUE_NOVELS_API_URL` are empty by default so the
  browser uses the same-origin `/api` nginx proxy paths. Setting one replaces
  the `/api` prefix with a full service URL, and the browser then calls the
  service paths directly.

Changing the OAuth client secret requires rebuilding both `auth-api` and
`frontend` with `docker compose -f docker-compose.prod.yml --env-file
.env.production up --build -d` so both containers use the same value.

### Upgrades and persistence

To upgrade a service, change its version variable in `.env.production` and run
the same `up --build -d` command. Compose rebuilds only the changed service
image and recreates that container.

The production project name is `albedo-prod`, so it does not collide with the
local development containers. It creates the named volumes
`albedo-prod_mysql-data` and `albedo-prod_novels-chapter-content`. Normal
`down`, `stop`, `start`, and version upgrades preserve those volumes. Only
delete them intentionally:

```bash
docker compose -f docker-compose.prod.yml --env-file .env.production down --volumes
```

Back up the MySQL schemas while the stack is running:

```bash
docker compose -f docker-compose.prod.yml --env-file .env.production exec -T mysql \
  sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --single-transaction --databases "$MYSQL_DATABASE" "$NOVELS_MYSQL_DATABASE"' \
  > mysql-backup.sql
```

MySQL is not published on a host port in the production stack. Chapter bodies
remain in `albedo-prod_novels-chapter-content`; the auth and novels schemas
remain in `albedo-prod_mysql-data`. Back up the chapter volume using your normal
volume backup process. The JWT signing key is a host file outside any volume;
back up the file at `AUTH_JWT_SIGNING_KEY_PATH` with `.env.production`.

### Upgrading from v0.1.0 to v0.2.0

The first upgrade from `v0.1.0` needs more than a version change. Auth `v0.2.0`
manages its schema with Flyway and signs tokens only with the RSA key; novels
`v0.2.0` reads `AUTH_AUDIENCES` and applies schema migrations `0002`–`0010` at
startup. Run every command from this directory on the server, with the
`v0.1.0` stack still running. The examples use the default host ports.

```bash
alias prod='docker compose -f docker-compose.prod.yml --env-file .env.production'
```

1. **Back up.** Dump both schemas, copy the chapter volume with your volume
   backup process, and copy `.env.production` and the key file at
   `AUTH_JWT_SIGNING_KEY_PATH`:

   ```bash
   prod exec -T mysql \
     sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --single-transaction --routines --databases "$MYSQL_DATABASE" "$NOVELS_MYSQL_DATABASE"' \
     > mysql-backup-before-v0.2.0.sql
   cp .env.production .env.production.v0.1.0
   ```

2. **Check the auth schema against `V1`.** Flyway adopts the existing schema as
   version 1 without comparing it, so compare it first (the check from
   `docs/13_Database_Migrations_v1.md` in eXplosion, run inside the MySQL
   container):

   ```bash
   curl -fsSL -o V1__baseline.sql \
     https://raw.githubusercontent.com/pulbhaba/eXplosion/v0.2.0/auth-api/src/main/resources/db/migration/V1__baseline.sql
   prod exec -T mysql sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --no-data --skip-comments --compact "$MYSQL_DATABASE"' \
     | sed -E 's/ AUTO_INCREMENT=[0-9]+//' > existing.sql
   prod exec -T mysql sh -c 'exec mysql --user=root --password="$MYSQL_ROOT_PASSWORD" -e "CREATE DATABASE auth_v1_check"'
   prod exec -T mysql sh -c 'exec mysql --user=root --password="$MYSQL_ROOT_PASSWORD" auth_v1_check' < V1__baseline.sql
   prod exec -T mysql sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --no-data --skip-comments --compact auth_v1_check' \
     | sed -E 's/ AUTO_INCREMENT=[0-9]+//' > v1.sql
   prod exec -T mysql sh -c 'exec mysql --user=root --password="$MYSQL_ROOT_PASSWORD" -e "DROP DATABASE auth_v1_check"'
   diff existing.sql v1.sql
   ```

   The only expected differences on a `v0.1.0` database are three missing pen
   name columns: `display_name` in `users`, and `display_name` and
   `display_name_mod` in `users_aud`. Migration `V2` adds them. If `diff` shows
   anything else, stop: fix the schema as described in that guide and repeat
   the check before deploying.

3. **Check the signing key.** `AUTH_JWT_SIGNING_KEY_PATH` in `.env.production`
   must point at an unencrypted PKCS#8 RSA key (see
   [JWT signing key](#jwt-signing-key)); `openssl pkey -in <key file> -noout`
   must succeed. Auth `v0.2.0` does not start without it.

4. **Edit `.env.production`.** Set `AUTH_VERSION`, `NOVELS_VERSION`, and
   `FRONTEND_VERSION` to `v0.2.0`; delete `APP_AUTH_JWT_SIGNING_KEY` and
   `AUTH_AUDIENCE`; make sure `AUTH_AUDIENCES` is set (default
   `albedo-client,albedo-mobile`). Pull this repository so
   `docker-compose.prod.yml` no longer passes the legacy variables, then check
   the result with `prod config -q`.

5. **Deploy auth, then the rest.**

   ```bash
   prod up --build -d auth-api
   prod logs auth-api | grep -i flyway
   ```

   The log should show the schema baselined at version 1 and migrated to
   version 2. Once `prod ps` reports auth-api healthy, rebuild the others:

   ```bash
   prod up --build -d
   prod ps
   ```

   Novels applies its migrations and backfills chapter versions at startup.
   Every service must report `healthy`.

6. **Verify.**

   ```bash
   curl -fsS http://localhost:8081/oauth2/jwks    # one key with "kty":"RSA"
   curl -fsS http://localhost:8000/health
   curl -fsS http://localhost:8080/healthz
   ```

   Sign in through the frontend proxy, refresh, and call the catalog and an
   authenticated novels route (replace the placeholders; keep secrets out of
   shell history):

   ```bash
   curl -fsS -u 'albedo-client:<client secret>' \
     -d grant_type=password -d username='<user>' --data-urlencode password='<password>' \
     -d 'scope=read write' http://localhost:8080/api/oauth2/token
   curl -fsS -u 'albedo-client:<client secret>' \
     -d grant_type=refresh_token -d refresh_token='<refresh_token from above>' \
     http://localhost:8080/api/oauth2/token
   curl -fsS -H 'Authorization: Bearer <access_token>' http://localhost:8080/api/novels
   curl -fsS -H 'Authorization: Bearer <access_token>' http://localhost:8080/api/library
   ```

   Each call must succeed; the last one proves novels accepts the RSA-signed
   token and its audience. Then sign in from a browser, reload a page to
   confirm the session survives, and open the catalog and a chapter.
   Access tokens issued by `v0.1.0` were HS256 and no longer verify, so
   signed-in users may have to sign in again.

7. **Clean up.** Delete `existing.sql`, `v1.sql`, and `V1__baseline.sql`.
   Keep the database backup until the upgrade has been checked, then store or
   delete it like any other backup; it contains account data.

To roll back, restore `.env.production.v0.1.0`, check out the previous commit
of this repository (it still passes the legacy variables), and run
`prod up --build -d`. The auth migrations only add columns and the
`flyway_schema_history` table, so `v0.1.0` starts on the migrated schema;
novels migrations are also additive. Restore `mysql-backup-before-v0.2.0.sql`
only if data must be rolled back too.

#### Novels on AWS Lambda

This stack runs the novels FastAPI server, which migrates at startup. A Lambda
deployment of `albedo-novels-lambda-v0.2.0.zip` does not migrate at cold
start:

- Before switching the function code, run `migrate_mysql_database()` from
  `albedo_novels_infrastructure.composition` once as a one-off job against the
  deployed database (migrations plus the chapter version backfill from S3).
- Give the function at least 1024 MB of memory and a 15 s timeout for cover
  image processing.
- Set `AUTH_AUDIENCES` instead of `AUTH_AUDIENCE`, and grant the role access to
  the `covers/*` prefix of the bucket in addition to `novels/*` (see the
  albedo-novels README).

### Upgrading from v0.2.0 to v0.3.0

This upgrade moves auth to `v0.3.0`, novels to `v0.2.1`, and the frontend to
`v0.3.0`. No setting in `.env.production` changes apart from the versions.
What changes for the deployment and for users:

- **Auth runs Flyway `V3` at startup.** It changes the token and attribute
  columns of `oauth2_authorization` from `BLOB` to `MEDIUMBLOB`. The
  `ALTER TABLE` keeps the data, but it rewrites the table and briefly locks
  it, so back up the database first.
- **Sign-in prompts changed.** `/oauth2/authorize` now honours `prompt=login`
  and `max_age=0`: the hosted login session ends and the login form shows
  again, even for a user who is already signed in. `prompt=none` without a
  login session redirects back with `error=login_required`. The mobile apps
  use `prompt=login` after a sign-out. Requests without `prompt` still sign in
  silently when a login session exists.
- **Name and email validation is stricter.** Auth accepts a zero-width joiner
  or non-joiner in names only after a virama or between visible characters,
  and refuses emails that contain joiners or other hidden characters. Novels
  applies the same joiner rule to pen names, genre names, and takedown
  reasons. Existing stored values are not changed, but saving a value that
  breaks the rule now returns `400`.
- Novels `v0.2.1` has no schema migration. The frontend adds English and
  Sinhala with a language switch.

Run every command from this directory on the server, with the `v0.2.0` stack
still running (`prod` is the alias from the previous section):

1. **Back up.** Dump both schemas and copy `.env.production`:

   ```bash
   prod exec -T mysql \
     sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --single-transaction --routines --databases "$MYSQL_DATABASE" "$NOVELS_MYSQL_DATABASE"' \
     > mysql-backup-before-v0.3.0.sql
   cp .env.production .env.production.v0.2.0
   ```

2. **Edit `.env.production`.** Set `AUTH_VERSION=v0.3.0`,
   `NOVELS_VERSION=v0.2.1`, and `FRONTEND_VERSION=v0.3.0`, then check the
   result with `prod config -q`.

3. **Deploy auth, then the rest.**

   ```bash
   prod up --build -d auth-api
   prod logs auth-api | grep -E 'DbMigrate'
   ```

   The log should show the `auth` schema migrating from version 2 to version
   3 (`widen oauth2 authorization blobs`) and `now at version v3`. Once `prod ps` reports
   auth-api healthy, rebuild the others:

   ```bash
   prod up --build -d
   prod ps
   ```

   Every service must report `healthy`.

4. **Verify.** Run the checks from step 6 of the previous section: JWKS,
   health, sign-in and refresh through the frontend proxy, and an
   authenticated catalog and library call. Novels routes other than
   `/health` and covers need the bearer token. Tokens issued by `v0.2.0` stay
   valid, so users stay signed in. Then sign in from a browser, switch the
   language, and open the catalog and a chapter.

To roll back, restore `.env.production.v0.2.0` and run `prod up --build -d`.
Auth `v0.2.0` starts on the `V3` schema: Flyway logs a warning that the
schema version (3) is newer than its latest migration (2) and continues, and
the wider columns hold everything `v0.2.0` writes. Restore
`mysql-backup-before-v0.3.0.sql` only if data must be rolled back too.

A Lambda deployment of `albedo-novels-lambda-v0.2.1.zip` needs no migration
job; switch the function code.

### Upgrading from v0.3.0 to v0.4.0

This upgrade moves auth to `v0.4.0` and the frontend to `v0.4.1`; novels
stays at `v0.2.1`. It adds TOTP multi-factor authentication (two-step
sign-in). What changes for the deployment and for users:

- **A new required secret.** Auth encrypts each user's TOTP secret with
  `APP_AUTH_MFA_ENCRYPTION_KEY`. Compose refuses to start without it, so add
  it to `.env.production` before `up` (see
  [MFA encryption key](#mfa-encryption-key)). Keep it stable and back it up
  with the JWT signing key; there is no rotation procedure yet.
- **Auth runs Flyway `V4` at startup.** It creates the `user_mfa` and
  `user_mfa_recovery_codes` tables and does not change existing tables. Back
  up the database first anyway.
- **Two-step sign-in is opt-in.** Users turn it on from the account page in
  the web app (authenticator app plus ten single-use recovery codes). Once it
  is on, every password sign-in asks for a code: the web app sign-in, the
  password grant, and the hosted `/login` page used by the mobile apps, which
  continues to `/login/mfa` on the auth origin. Turning it on signs the user's
  other sessions out.
- **Lost authenticator.** An administrator clears a user's MFA with the auth
  `local-user mfa-reset --username <name>` command (see the eXplosion
  README); it also revokes the user's refresh tokens.
- Novels has no change. Tokens issued by `v0.3.0` stay valid, so users stay
  signed in.

Run every command from this directory on the server, with the `v0.3.0` stack
still running (`prod` is the alias from
[Upgrading from v0.1.0 to v0.2.0](#upgrading-from-v010-to-v020)):

1. **Back up.** Dump both schemas and copy `.env.production`:

   ```bash
   prod exec -T mysql \
     sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --single-transaction --routines --databases "$MYSQL_DATABASE" "$NOVELS_MYSQL_DATABASE"' \
     > mysql-backup-before-v0.4.0.sql
   cp .env.production .env.production.v0.3.0
   ```

2. **Edit `.env.production`.** Generate the MFA key and add it:

   ```bash
   openssl rand -base64 32
   # add the output as APP_AUTH_MFA_ENCRYPTION_KEY=<value>
   ```

   Store a copy of the key with your other backed-up secrets. Set
   `AUTH_VERSION=v0.4.0` and `FRONTEND_VERSION=v0.4.1`, keep
   `NOVELS_VERSION=v0.2.1` and `SPRING_PROFILES_ACTIVE=prod`, then check the
   result with `prod config -q`.

3. **Deploy auth, then the rest.**

   ```bash
   prod up --build -d auth-api
   prod logs auth-api | grep -E 'DbMigrate'
   ```

   The log should show the `auth` schema migrating from version 3 to version
   4 (`add mfa`) and `now at version v4`. Once `prod ps` reports auth-api
   healthy, rebuild the others:

   ```bash
   prod up --build -d
   prod ps
   ```

   Every service must report `healthy`.

4. **Verify.** Run the checks from step 6 of
   [Upgrading from v0.1.0 to v0.2.0](#upgrading-from-v010-to-v020): JWKS,
   health, sign-in and refresh through the frontend proxy, and an
   authenticated catalog and library call. Then, in a browser, sign in with a
   test account, turn on two-step sign-in from the account page (scan the QR
   code with the authenticator app), sign out, and sign in again with a code
   from the app. The password grant for that account now asks for the code:

   ```bash
   # Without a code: 400 {"error":"mfa_required"}
   curl -sS -u 'albedo-client:<client secret>' \
     -d grant_type=password -d username='<user>' --data-urlencode password='<password>' \
     -d 'scope=read write' http://localhost:8080/api/oauth2/token
   # With the code the app shows now: 200 with tokens
   curl -fsS -u 'albedo-client:<client secret>' \
     -d grant_type=password -d username='<user>' --data-urlencode password='<password>' \
     -d mfa_code='<code>' -d 'scope=read write' http://localhost:8080/api/oauth2/token
   ```

   Turn two-step sign-in off again afterwards if the account should not keep
   it.

To roll back, set `AUTH_VERSION=v0.3.0` and `FRONTEND_VERSION=v0.3.0` in
the current `.env.production` and run `prod up --build -d`. Do not restore
`.env.production.v0.3.0`: it has no `APP_AUTH_MFA_ENCRYPTION_KEY`, and this
repository's Compose file refuses to start without it (`required variable
APP_AUTH_MFA_ENCRYPTION_KEY is missing a value: Set
APP_AUTH_MFA_ENCRYPTION_KEY in .env.production`). Keep the key after a
rollback; the stored MFA secrets need it.

Auth `v0.3.0` starts on the `V4` schema: Flyway logs a warning that the
schema version (4) is newer than its latest migration (3) and continues.
`v0.3.0` does not know about MFA, so **users who turned on two-step sign-in
sign in with their password alone until auth is upgraded again**. Their MFA
settings are kept and apply again to new sign-ins after the upgrade, but a
session or refresh token obtained during the rollback keeps working without a
code until it expires or the user signs out. Restore
`mysql-backup-before-v0.4.0.sql` only if data must be rolled back too.

### Upgrading from v0.4.x to v0.5.0

This upgrade moves auth from `v0.4.0` to `v0.5.0` and the frontend from
`v0.4.0` or `v0.4.1` to `v0.5.0`; novels stays at `v0.2.1`. There is no
schema migration and no new setting: only the two versions change in
`.env.production`. What changes for the deployment and for users:

- **Administrators can reset two-step sign-in.** On the admin user page, a
  user with two-step sign-in shows "Reset two-step sign-in". It removes the
  user's authenticator secret and recovery codes and ends their sessions; the
  user then signs in with the password alone and can set it up again. Use it
  when a user has lost both the authenticator and the recovery codes (the
  auth `local-user mfa-reset` command remains for when no administrator can
  sign in). An administrator cannot reset their own account here.
- **The password grant answers `400 invalid_grant` for bad credentials.** A
  wrong password, an unknown user and a locked or disabled account now answer
  `400 {"error":"invalid_grant"}` instead of `401` with an empty body.
  `mfa_required` and `invalid_mfa_code` are unchanged. The web app and the
  mobile apps (hosted login) need no change; update any other client that
  calls `/oauth2/token` with `grant_type=password` and checks for `401`.
- **Lockout counts each failed sign-in once.** Before, one wrong password
  through the password grant counted as two failed attempts, so accounts
  locked after fewer tries than configured.
- Tokens issued by `v0.4.x` stay valid, so users stay signed in.

Run every command from this directory on the server, with the `v0.4.x` stack
still running (`prod` is the alias from
[Upgrading from v0.1.0 to v0.2.0](#upgrading-from-v010-to-v020)):

1. **Back up.** No migration runs, but take the usual dump and copy
   `.env.production`:

   ```bash
   prod exec -T mysql \
     sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --single-transaction --routines --databases "$MYSQL_DATABASE" "$NOVELS_MYSQL_DATABASE"' \
     > mysql-backup-before-v0.5.0.sql
   cp .env.production .env.production.v0.4
   ```

2. **Edit `.env.production`.** Set `AUTH_VERSION=v0.5.0` and
   `FRONTEND_VERSION=v0.5.0`, keep `NOVELS_VERSION=v0.2.1` and the MFA key,
   then check the result with `prod config -q`.

3. **Deploy.**

   ```bash
   prod up --build -d
   prod ps
   ```

   Every service must report `healthy`. `prod logs auth-api | grep -E
   'DbMigrate'` reports the schema up to date at version 4.

4. **Verify.** Run the checks from step 6 of
   [Upgrading from v0.1.0 to v0.2.0](#upgrading-from-v010-to-v020): JWKS,
   health, sign-in and refresh through the frontend proxy, and an
   authenticated catalog and library call. A wrong password on the password
   grant now answers `400`:

   ```bash
   # 400 {"error":"invalid_grant"}
   curl -sS -u 'albedo-client:<client secret>' \
     -d grant_type=password -d username='<user>' --data-urlencode password='wrong' \
     -d 'scope=read write' http://localhost:8080/api/oauth2/token
   ```

   This counts as one failed attempt for that account. Then sign in to the
   web app as an administrator, open a test user that has two-step sign-in
   on, and check the page shows "Two-step sign-in" as on with the "Reset
   two-step sign-in" action. Reset it only for a test account.

To roll back, restore `.env.production.v0.4` (it has the same MFA key and the
previous versions) and run `prod up --build -d`. The schema is unchanged, so
no data restore is needed. MFA resets made on `v0.5.0` stay in effect: those
users sign in with the password alone until they set up two-step sign-in
again.

### Upgrading the frontend from v0.5.0 to v0.5.1

This upgrade changes only the frontend, from `v0.5.0` to `v0.5.1`; auth stays
at `v0.5.0` and novels at `v0.2.1`. There is no schema change and no new
setting. Times from the auth service (the admin user page's Created and
Updated, and when a writer request was resolved) now show in the viewer's
time zone; before, they showed the UTC clock time.

1. **Edit `.env.production`.** Copy it first
   (`cp .env.production .env.production.v0.5.0`), set
   `FRONTEND_VERSION=v0.5.1`, then check the result with `prod config -q`.

2. **Deploy.**

   ```bash
   prod up --build -d frontend
   prod ps
   ```

   Every service must report `healthy`.

3. **Verify.** Sign in to the web app as an administrator and open a user
   you changed recently: Created and Updated show your local time, not UTC.

To roll back, restore `.env.production.v0.5.0` and run
`prod up --build -d frontend`. No data is affected.

### Upgrading the frontend from v0.5.1 to v0.6.0

This upgrade changes only the frontend, from `v0.5.1` to `v0.6.0`; auth stays
at `v0.5.0` and novels at `v0.2.1`. There is no schema change and no new
setting. The web app now serves the Literata (serif) and Inter (sans-serif)
reading fonts, with Noto Sinhala for Sinhala text, from its own bundle instead
of relying on device fonts; no font is loaded from a third-party CDN. The
browser tab shows the Siththara logo instead of the default favicon.

1. **Edit `.env.production`.** Copy it first
   (`cp .env.production .env.production.v0.5.1`), set
   `FRONTEND_VERSION=v0.6.0`, then check the result with `prod config -q`.

2. **Deploy.**

   ```bash
   prod up --build -d frontend
   prod ps
   ```

   Every service must report `healthy`.

3. **Verify.** Open the web app and a chapter in the reader: serif text
   uses Literata, and the browser's network panel shows the `.woff2` font
   files loading from the app's own origin with `200`.

To roll back, restore `.env.production.v0.5.1` and run
`prod up --build -d frontend`. No data is affected.

### Upgrading auth from v0.5.0 to v0.5.1

This upgrade changes only auth, from `v0.5.0` to `v0.5.1`; novels stays at
`v0.2.1` and the frontend at `v0.6.0`. There is no schema change and no new
setting. Behind a TLS proxy that publishes auth on a port other than 443, the
hosted login redirect and the return to `/oauth2/authorize` after sign-in now
keep the `AUTH_ISSUER` port, so mobile PKCE sign-in reaches the hosted login
and returns to the app. Deployments with auth on port 443 see no change.

1. **Edit `.env.production`.** Copy it first
   (`cp .env.production .env.production.v0.5.0`), set
   `AUTH_VERSION=v0.5.1`, then check the result with `prod config -q`.

2. **Deploy.**

   ```bash
   prod up --build -d auth-api
   prod ps
   ```

   Every service must report `healthy`.

3. **Verify.** Request the authorization endpoint without a session (a GET;
   `curl -I` sends HEAD, which this endpoint does not answer with a redirect):

   ```bash
   curl -s -o /dev/null -D - "$AUTH_ISSUER/oauth2/authorize?response_type=code&client_id=albedo-mobile&scope=read%20write&redirect_uri=org.akbo.albedo.novels:/oauth2redirect&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
   ```

   The response is `302` with `location: <AUTH_ISSUER>/login`, including the
   issuer's port.

To roll back, restore `.env.production.v0.5.0` and run
`prod up --build -d auth-api`. No data is affected.

### Upgrading auth from v0.5.1 to v0.6.0

This upgrade changes only auth, from `v0.5.1` to `v0.6.0`; novels stays at
`v0.2.1` and the frontend at `v0.6.0`. There is no schema migration. On its
first start, auth registers the `albedo-cli` public PKCE client for the
[albedo command-line tool](#albedo-command-line-tool) when the row is absent;
existing clients and sessions are unchanged.

1. **Edit `.env.production`.** Copy it first
   (`cp .env.production .env.production.v0.5.1`), set
   `AUTH_VERSION=v0.6.0`, and add `albedo-cli` to `AUTH_AUDIENCES`
   (`AUTH_AUDIENCES=albedo-client,albedo-mobile,albedo-cli`). The
   `APP_AUTH_CLI_*` settings are optional; their defaults match
   `.env.production.example`. Check the result with `prod config -q`.

2. **Deploy.** Novels is recreated only to pick up the new audience list.

   ```bash
   prod up --build -d auth-api novels-api
   prod ps
   ```

   Every service must report `healthy`.

3. **Verify.** Request the authorization endpoint for the new client with a
   loopback redirect on an arbitrary port (a GET; `curl -I` sends HEAD):

   ```bash
   curl -s -o /dev/null -D - "$AUTH_ISSUER/oauth2/authorize?response_type=code&client_id=albedo-cli&scope=read%20write&redirect_uri=http://127.0.0.1:53682/callback&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
   ```

   The response is `302` with `location: <AUTH_ISSUER>/login`. An unknown
   client or rejected redirect URI answers `400` instead. Then sign in with
   `albedo login` and run `albedo novels list` to confirm novels accepts the
   token.

To roll back, restore `.env.production.v0.5.1` and run
`prod up --build -d auth-api novels-api`. The `albedo-cli` row stays in the
`auth` database and is unused by `v0.5.1`; no other data is affected.

### Upgrading auth from v0.6.0 to albedo-auth v0.1.0 (eXplosion v0.7.0)

The auth service is now eXplosion, and `AUTH_VERSION` names an albedo-auth
release instead of an auth jar: albedo-auth `v0.1.0` pins eXplosion `v0.7.0`.
Novels and the frontend are unchanged. Albedo keeps its clients, roles,
redirects and token subjects through the `albedo` profile, so issued tokens
stay valid. What changes on the first start:

- Flyway runs migrations `V5` to `V8`: an opaque `subject` per user, the
  Spring Session tables, roles stored as strings, and email verification
  tables. They change the schema, so rolling back means restoring the backup.
- Sign-in sessions move to the database and the session cookie becomes
  `SESSION`; anyone in the middle of a hosted sign-in starts again.
- Passwords are rehashed with Argon2id the next time each user signs in.
- The `prod` profile refuses to start while a development fallback is in use:
  it lists every problem at once in the log.
- Social sign-in links to an existing account only when the provider reports a
  verified email that matches a verified account email. Users affected can
  still sign in with their password.

1. **Back up** the database and copy the environment file:

   ```bash
   prod exec -T mysql \
     sh -c 'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --single-transaction --routines --databases "$MYSQL_DATABASE" "$NOVELS_MYSQL_DATABASE"' \
     > mysql-backup-before-explosion.sql
   cp .env.production .env.production.v0.6.0
   ```

2. **Edit `.env.production`** (compare with `.env.production.example`):
   - `AUTH_VERSION=v0.1.0`.
   - `SPRING_PROFILES_ACTIVE=prod,albedo`, or remove the line to use that default.
   - `APP_AUTH_CORS_ALLOWED_ORIGINS`: the frontend's public origin (scheme,
     host and port), for example `https://albedo.example.com`.
   - `APP_AUTH_CLIENT_SECRET`: at least 16 characters and not a development
     value. The frontend build embeds it, so if you change it, rebuild the
     frontend too.
   - `ENCRYPT_SECRET` and `ENCRYPT_SALT`: long random values, not the
     placeholders. Changing them only invalidates password reset links that
     are still outstanding.

   Check the result with `prod config -q`.

3. **Deploy:**

   ```bash
   prod up --build -d auth-api      # add frontend if the client secret changed
   prod ps
   ```

   If auth-api does not become healthy, read `prod logs auth-api`: the
   production check names each setting it refuses.

4. **Verify:** `curl -s "$AUTH_ISSUER/.well-known/openid-configuration"` returns
   the discovery document, then sign in on the web app, the mobile app and
   `albedo login`.

To roll back, stop auth-api, restore `mysql-backup-before-explosion.sql`,
restore `.env.production.v0.6.0` and run `prod up --build -d auth-api`.

## Local development getting started

1. Clone the workspace using the Albedo manifest. The albedo-auth and novels
   repositories must be checked out at `backend/albedo-auth/` and
   `backend/novels/`, with the frontend at `frontend/`. eXplosion's source is
   not needed: the auth image downloads the release named in
   `backend/albedo-auth/EXPLOSION_VERSION`.
2. Copy `.env.example` to `.env` and adjust values for your local environment:

   ```bash
   cp .env.example .env
   ```

3. Start the stack from this directory:

   ```bash
   docker compose up --build -d
   ```

   If the Compose v2 plugin is unavailable, use the equivalent
   `docker-compose up --build -d` command with Compose 1.29 or newer.

4. Verify the services:
   - MySQL is available on `localhost:3306`.
   - Auth API is available on `localhost:8080` (or `AUTH_HOST_PORT`). Its
     container health check calls the anonymous readiness probe
     `/actuator/health/readiness`, and
     `novels-api` and `frontend` wait until it reports healthy.
   - Novels API is available on `localhost:8000`; its unauthenticated health
     endpoint is `http://localhost:8000/health`.
   - Frontend is available on `http://localhost:8081`.

   The frontend container installs its local Node dependencies on startup. Its
   dev server proxies `/api/oauth2`, `/api/public`, `/api/user`, and
   `/api/admin` to `auth-api:8080`, and `/api/novels`, `/api/library`, and
   `/api/manuscripts` to `novels-api:8000`, stripping the `/api` prefix the
   same way as the production nginx. The proxy is defined in the frontend
   repository and read when the dev server starts, so restart the `frontend`
   container after switching to a frontend branch that changes it.

## Local development configuration

### MySQL

- `MYSQL_ROOT_PASSWORD`: Root password for MySQL.
- `MYSQL_DATABASE`: Auth schema created by the MySQL image at startup (default
  `auth`).
- `NOVELS_MYSQL_DATABASE`: Separate schema used by novels-api on the same
  server (default `novels`). The novels service creates the schema and its
  tables at startup if they do not exist.

Compose stores the MySQL data directory in the named `mysql-data` volume, so
both the `auth` and `novels` schemas survive container replacement, image
upgrades, and normal `docker compose stop` / `docker compose start` or
`docker compose down` operations. Only remove this volume intentionally with
`docker compose down --volumes` or by deleting the volume directly.

If an existing stack started before the named volume was added, its data is in
that MySQL container rather than the new volume. Back up and restore it before
recreating the container:

```bash
# Run from this directory while the existing stack is running.
docker exec albedo-mysql sh -c \
  'exec mysqldump --user=root --password="$MYSQL_ROOT_PASSWORD" --single-transaction --databases "$MYSQL_DATABASE" "$NOVELS_MYSQL_DATABASE"' \
  > mysql-backup.sql

docker compose down
docker compose up -d mysql

# Wait until `docker compose ps` reports that MySQL is healthy.

docker exec -i albedo-mysql sh -c \
  'exec mysql --user=root --password="$MYSQL_ROOT_PASSWORD"' \
  < mysql-backup.sql

docker compose up -d
```

Keep `mysql-backup.sql` until the restored data has been checked, then delete
it because it contains the database contents. The `down` command above stops
the services but does not delete Docker volumes.

### Auth API

- `SPRING_PROFILES_ACTIVE`: Spring profiles (default `dev,albedo`). The
  `albedo` profile comes from the albedo-auth checkout at
  `../backend/albedo-auth`, whose `config/` directory Compose mounts at
  `/app/config`; without it auth registers no OAuth client.
- `SPRING_DATASOURCE_URL`: JDBC URL pointing to MySQL.
- `SPRING_DATASOURCE_USERNAME`: MySQL username.
- `SPRING_DATASOURCE_PASSWORD`: MySQL password.
- `AUTH_HOST_PORT`: Host port mapped to the auth container's port 8080
  (default `8080`). If `8080` is already in use, change this and set both
  `AUTH_ISSUER` and `APP_AUTH_CLIENT_REDIRECT_URI` to the browser-facing host
  and port.
- `AUTH_ISSUER`: Public issuer claim written into access tokens and expected
  by novels-api (default `http://localhost:8080`).
- `APP_AUTH_CLIENT_ID`, `APP_AUTH_CLIENT_SECRET`,
  `APP_AUTH_CLIENT_SCOPES`, and `APP_AUTH_CLIENT_REDIRECT_URI`: Web OAuth
  client settings.
- `APP_AUTH_MOBILE_CLIENT_ID`, `APP_AUTH_MOBILE_REDIRECT_URIS`, and
  `APP_AUTH_MOBILE_SCOPES`: Public PKCE client settings for the native apps.
- `APP_AUTH_CLI_CLIENT_ID`, `APP_AUTH_CLI_REDIRECT_URIS`, and
  `APP_AUTH_CLI_SCOPES`: Public PKCE client settings for the albedo
  command-line tool (auth `v0.6.0` or later; see
  [Albedo command-line tool](#albedo-command-line-tool)).
- `APP_AUTH_MFA_ENCRYPTION_KEY` and `APP_AUTH_MFA_ISSUER`: MFA settings. The
  key may be blank only with the `dev` profile, where auth falls back to a
  fixed, publicly known development key that protects nothing (MFA enrolled
  under it stops working once a real key is set). A non-blank invalid value
  fails startup. Set a real key (`openssl rand -base64 32`) to run another
  profile locally. The issuer is the authenticator label (default `Albedo`).

With the `dev` profile and no key configured, auth-api generates a JWT signing
key on first start at `/app/data/jwt-signing-key.pem`. Compose keeps that
directory in the named `auth-data` volume, so the key, and the tokens it
signed, survive container recreation. `docker compose down --volumes` deletes
it; the next start generates a new key and earlier access tokens stop
verifying.

When browsers reach the stack through another hostname or IP address, set
`AUTH_ISSUER` to the server's externally visible auth origin and set
`APP_AUTH_CLIENT_REDIRECT_URI` to
`<auth-origin>/login/oauth2/code/albedo-client`. The redirect URI must match
what the browser uses exactly; `AUTH_HOST_PORT` only controls the port bound by
Docker. The defaults use `localhost` and `127.0.0.1` for development from the
same machine.

### Novels API

- `NOVELS_HOST_PORT` / `NOVELS_CONTAINER_PORT`: Host and container ports for
  the local HTTP server (default `8000`).
- `AUTH_ISSUER`, `AUTH_AUDIENCES`, and `AUTH_JWKS_URL`: JWT verification
  settings. `AUTH_ISSUER` must match the public `iss` claim in access tokens.
  `AUTH_AUDIENCES` is a comma-separated list of accepted client IDs (auth sets
  the token `aud` claim to the requesting client); the default
  `albedo-client,albedo-mobile,albedo-cli` accepts web, mobile, and
  command-line tool tokens. It replaces the
  legacy single-value `AUTH_AUDIENCE`, which local Compose no longer passes.
  `AUTH_JWKS_URL` uses the internal `auth-api` service name.
- Compose sets `NOVELS_DB_URL` to the `novels` schema on the shared MySQL
  server. Novel metadata, library favorites, and chapter metadata are loaded
  and stored through the SQLAlchemy repositories.
- `NOVELS_CHAPTER_CONTENT_DIR`: Container directory for chapter version files.
  Compose mounts the named `novels-chapter-content` volume there, so local
  chapter bodies survive novels-api container replacement. Remove the data
  intentionally with `docker compose down --volumes`.

### Frontend

- `FRONTEND_HOST_PORT`: Host port for the Vue development server (default
  `8081`; the API services already use 8080 and 8000).
- The container sets `VUE_AUTH_PROXY_TARGET=http://auth-api:8080` and
  `VUE_NOVELS_PROXY_TARGET=http://novels-api:8000` so the browser can keep
  using relative `/api/...` paths.
- The dev server proxy does not send `X-Forwarded-For`, and local auth-api
  keeps the default trusted proxies (loopback only). Auth therefore sees every
  browser request made through the frontend as coming from the frontend
  container, so all local browsers share one auth rate-limit window (5
  requests per minute by default). See
  [Trusted proxy and client addresses](#trusted-proxy-and-client-addresses)
  for the production setup.

## Mobile development

The Android and iOS repositories are native clients and are not Compose
services. On startup, auth-api registers the `albedo-mobile` public PKCE client
from these settings (defaults in `docker-compose.yml` and `.env.example`):

| Variable | Default | Meaning |
| --- | --- | --- |
| `APP_AUTH_MOBILE_CLIENT_ID` | `albedo-mobile` | Public client ID (no secret; PKCE `S256` required). |
| `APP_AUTH_MOBILE_REDIRECT_URIS` | `org.akbo.albedo.novels:/oauth2redirect` | Comma-separated redirect URIs; the custom scheme used by both apps. |
| `APP_AUTH_MOBILE_SCOPES` | `read,write` | Allowed scopes. OIDC is not enabled, so do not request `openid`. |

Novels accepts mobile access tokens because `AUTH_AUDIENCES` includes
`albedo-mobile`.

Auth registers the client only when it is absent from the `auth` database.
Changing these values later has no effect on an existing database until the
stored `oauth2_registered_client` row is updated or deleted (or the volumes are
removed with `docker compose down --volumes`).

Native clients call the published service ports directly, not the frontend
`/api/...` proxy. With the default `AUTH_HOST_PORT=8080` and
`NOVELS_HOST_PORT=8000`:

| Client | Auth API | Novels API |
| --- | --- | --- |
| Android emulator | `http://10.0.2.2:8080` | `http://10.0.2.2:8000` |
| iOS simulator | `http://localhost:8080` | `http://localhost:8000` |

`10.0.2.2` is the Android emulator's alias for the host loopback interface;
the iOS simulator shares the host network, so `localhost` works there. The
apps open `<auth>/oauth2/authorize` in the system browser, sign in on the
hosted `/login` page, and exchange the code at `<auth>/oauth2/token`. Both are
plain HTTP, so the apps allow cleartext only for these development hosts.

Issuer and host considerations:

- Access tokens always carry `iss` = `AUTH_ISSUER` (`http://localhost:8080` by
  default), whichever host the app used to reach auth. Novels compares `iss`
  with its own `AUTH_ISSUER`, which Compose sets from the same variable, so
  tokens obtained through `10.0.2.2` still verify. Do not set `AUTH_ISSUER` to
  `http://10.0.2.2:8080`: web tokens would then fail on the host, and novels
  fetches keys from `AUTH_JWKS_URL`, not from the issuer.
- The authorization-server metadata
  (`/.well-known/oauth-authorization-server`) advertises endpoints under
  `AUTH_ISSUER`. On the Android emulator `localhost` is the emulator itself,
  so configure the authorize and token endpoints from the emulator base URL
  instead of using discovery, or run `adb reverse tcp:8080 tcp:8080` and
  `adb reverse tcp:8000 tcp:8000` and use `localhost` like the simulator.
- If `AUTH_HOST_PORT` or `NOVELS_HOST_PORT` is overridden, replace the ports in
  the URLs above and set `AUTH_ISSUER` to the auth origin used by browsers.
- For a physical device on the LAN, use the host's LAN address for both
  services and set `AUTH_ISSUER` to that auth origin (as for other browsers;
  see [Auth API](#auth-api)).

## Albedo command-line tool

The albedo command-line tool (`albedo`) signs in with the `albedo-cli` public
PKCE client and edits the signed-in writer's own novels. It is not a Compose
service. On startup, auth `v0.6.0` or later registers the client from these
settings (defaults in both Compose files and the environment examples):

| Variable | Default | Meaning |
| --- | --- | --- |
| `APP_AUTH_CLI_CLIENT_ID` | `albedo-cli` | Public client ID (no secret; PKCE `S256` required). |
| `APP_AUTH_CLI_REDIRECT_URIS` | `http://127.0.0.1/callback` | Comma-separated redirect URIs. The tool listens on a loopback port and sends `http://127.0.0.1:<port>/callback`; auth ignores the port of a loopback redirect (RFC 8252), so any port matches. |
| `APP_AUTH_CLI_SCOPES` | `read,write` | Allowed scopes. OIDC is not enabled, so do not request `openid`. |

As with the mobile client, auth registers the client only when it is absent
from the `auth` database. An existing database gets the `albedo-cli` row on
the first start of auth `v0.6.0`; changing these values later has no effect
until the stored `oauth2_registered_client` row is updated or deleted.

Novels rejects command-line tool tokens unless `AUTH_AUDIENCES` includes
`albedo-cli`. The Compose default includes it, but a `.env` or
`.env.production` that sets `AUTH_AUDIENCES` explicitly must add it.

The tool needs two base URLs:

- `auth_base_url`: the direct auth origin, which is the issuer
  (`AUTH_ISSUER`). Sign-in, token exchange, and logout use
  `/oauth2/authorize`, `/oauth2/token`, `/oauth2/revoke`, and `/user/...`
  under this origin, so do not use the frontend `/api` proxy here. Locally
  this is `http://localhost:8080`; in production it is the TLS auth origin
  from `AUTH_ISSUER` (for example `https://<host>:8443`).
- `api_base_url`: the novels API root, without an `/api` suffix when called
  directly. Locally this is `http://localhost:8000`; in production use the
  frontend proxy, `https://<host>/api`, which forwards `/api/manuscripts`,
  `/api/genres`, and `/api/covers` to novels.

Example `~/.config/albedo/config.toml`:

```toml
default_profile = "local"

[profiles.local]
auth_base_url = "http://localhost:8080"
api_base_url  = "http://localhost:8000"

[profiles.prod]
auth_base_url = "https://<host>:8443"
api_base_url  = "https://<host>/api"
# client_id = "albedo-cli"   # optional; set it only if APP_AUTH_CLI_CLIENT_ID differs
```

Writer operations need an account with the `ROLE_EDITOR` role; other accounts
can sign in but novels answers `403` to manuscript changes.

## Notes

- The auth-api and novels-api build contexts use sibling repositories at
  `../backend/albedo-auth` and `../backend/novels`. This keeps the Compose file
  outside the service repositories.
- To run the local stack on unreleased eXplosion source, add an untracked
  `docker-compose.override.yml` with the path of your eXplosion checkout:

  ```yaml
  services:
    auth-api:
      build:
        context: ../../eXplosion
        dockerfile: auth-api/Dockerfile
  ```
- Compose reads a local `.env` file when present. `.env.example` contains
  development-only placeholder credentials. Replace `MYSQL_ROOT_PASSWORD`,
  `SPRING_DATASOURCE_PASSWORD`, and `APP_AUTH_CLIENT_SECRET` before exposing the
  stack beyond this machine, and never commit the populated `.env` file.
- Compose runs novels-api with `NOVELS_DB_URL` configured, so it starts with an
  empty `novels` schema when no books have been created. Created novels,
  favorites, and chapter metadata persist in `mysql-data`; chapter bodies
  persist separately in `novels-chapter-content`. Direct novels runs without
  `NOVELS_DB_URL` retain the in-memory composition.
- This stack does not provision an AWS S3 bucket or Lambda execution role. The
  Lambda composition uses S3 for chapter content; this Compose stack uses the
  filesystem-backed adapter on the named local volume.
- The production stack imports release assets directly from the public
  `albedo-auth`, `eXplosion`, `albedo-novels`, and `albedo-fe` GitHub Releases. The manifest
  repository is private and is not part of the image build path.
- Both Compose files are validated by `.github/workflows/ci.yml` without
  starting containers.

## License

See the [LICENSE](../LICENSE) file (if applicable) or assume MIT.
