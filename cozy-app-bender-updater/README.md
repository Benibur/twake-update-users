# Bender App Update

A minimalist script to update a Cozy app on an instance through [Bender](https://bender.cozycloud.cc/).

## Prerequisites

You need a Bender personal API token, available from https://bender.cozycloud.cc/ -> Profile -> "Personal API token".

Provide it either through the `BENDER_TOKEN` environment variable (takes precedence):

```bash
export BENDER_TOKEN="<your-token>"
```

or by setting `HARDCODED_TOKEN` directly in the script.

## Usage

The app source can be given in two ways:

```bash
# a) full source, used as-is (registry, or a repository hosted outside GitHub)
./update-app-bender.sh <instance>[,<instance>...] <env> <slug> <source> [force]

# b) GitHub shorthand, expanded to git://github.com/<org/repo_name>.git#<branch>
./update-app-bender.sh <instance>[,<instance>...] <env> <slug> <org/repo_name> [branch] [force]
```

The script picks the form by looking for `://` in the 4th argument, so `force`
moves up one position in the full-source form.

- `instance`: the target instance(s), comma-separated, e.g. `inst1.mycozy.cloud,inst2.mycozy.cloud`
- `env`: the environment, e.g. `prod`
- `slug`: the app slug, e.g. `home`
- `source`: a full `<scheme>://<rest>` source, sent unchanged, e.g. `registry://drive/stable` or `git://git.example.org/some/app.git#main`. The branch, when relevant, is part of the URL (`…#main`)
- `org/repo_name`: the GitHub repository with its organization, e.g. `cozy/cozy-home` or `linagora/twake-drive`
- `branch`: the branch to deploy — shorthand form only (optional, defaults to `build`)
- `force`: `true` or `false`, whether to force the update (optional, defaults to `true`). Only meaningful when the app is already installed — the install endpoint has no such parameter

## Install vs. update

The API exposes two distinct endpoints, and using the wrong one fails:

| | endpoint | body |
| --- | --- | --- |
| install | `POST /instances/{env}/{domain}/apps` | `{"slug","source"}` |
| update | `PUT /instances/{env}/{domain}/apps/{slug}` | `{"force","source"}` |

`PUT` on an app that is not installed makes the stack answer 404, surfaced by
Bender as `Bad response from instance: 404`. The script therefore lists the apps
installed on each instance first and picks the right endpoint by itself — the
same command installs the app where it is missing and updates it where it is
already there.

Calls are made with `?synchronous=true`, so the script reports the real outcome
(`state=ready` and the deployed version). Without it the call merely queues the
job: it answers `{"ok":true,"state":"installing"}` immediately, the app only
shows up on the instance minutes later, and any failure after that point goes
unnoticed.

Note that in synchronous mode a failure comes back as **HTTP 200** with
`{"ok":false}` (e.g. `{"data":"Application manifest is not reachable","ok":false}`),
which `curl --fail-with-body` cannot catch — the script checks the response body
as well as the status code.

The listing can lag behind reality, so a call contradicted by the API is retried
once against the other endpoint:

| first attempt | API answer | retried as |
| --- | --- | --- |
| update | `Application is not installed` | install |
| install | `Application with same slug already exists` | update |

## Why this is sequential

Instances are processed one after another. A parallel mode was implemented,
measured, then **removed**: it gained nothing, because **the API serialises
requests server-side**.

| | sequential | parallel |
| --- | --- | --- |
| 2 listings, 2 distinct instances | 1.29 s | 1.26 s (2 at once) |
| 4 listings, 2 distinct instances | 2.91 s | 2.69 s (4 at once) |
| 6 listings, same instance | 4.5 s | 3.9 s (6 at once) |
| full deploy on 2 distinct instances | ~4.0 s | ~3.6 s (2 at once) |
| 6 updates of one app, same instance | ~13 s | **~60 s** (6 at once) |

A single listing takes ~0.7 s, so two in flight should cost ~0.7 s, not 1.26 s —
two concurrent calls cost exactly what two sequential ones cost, even when they
target *different* instances. The same harness parallelises fine against another
host (4 requests to example.com: 0.27 s sequential vs 0.08 s parallel), which
rules out a local bottleneck. And concurrent writes to one instance are far
worse than sequential ones.

So the extra machinery (temp directory, background jobs, per-instance output
buffering) bought no speed and was dropped in favour of a plain loop. Should
Bender stop serialising one day, bringing it back means running `deploy_instance`
in the background per instance, buffering each one's output to a temp file, and
printing those files in order once all jobs have finished.

Measured in July 2026 against `bender.cozycloud.cc` with a personal API token;
the serialisation may well be per-token rather than global.

## Known token limitations

Observed with a standard personal token:

- `force: true` is rejected with `You are not authorized to force application update.`
  Since the script defaults `force` to `true`, pass `false` explicitly unless
  your token is allowed to force updates.
- `DELETE .../apps/{slug}` (uninstall) answers 403.

Examples:

```bash
./update-app-bender.sh inst1.mycozy.cloud,inst2.mycozy.cloud prod drive registry://drive/stable
./update-app-bender.sh inst1.mycozy.cloud,inst2.mycozy.cloud prod notes git://git.example.org/some/app.git#main false
./update-app-bender.sh inst1.mycozy.cloud,inst2.mycozy.cloud prod home cozy/cozy-home build
```

The update is applied to each instance in turn. If some instances fail, the
script keeps going, lists the failed instances at the end, and exits with a
non-zero status.

## License

MIT