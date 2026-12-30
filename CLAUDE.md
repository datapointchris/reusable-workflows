# reusable-workflows

Reusable GitHub Actions workflows, called from other repositories with
`uses: datapointchris/reusable-workflows/.github/workflows/<file>@v1`. The
README says what each one does and what a caller writes.

## Layout

- `.github/workflows/python-semantic-release.yml`, `python-publish.yml`,
  `go-semantic-release.yml`, `go-release-assets.yml`, `image-build.yml`,
  `delete-run-artifact.yml`, `docs-deploy.yml`, `static-site-release.yml`,
  `cross-platform.yml` and `webapp-deploy.yml` are the product. Each carries
  its inputs and outputs under `on.workflow_call`.
- `.github/workflows/validate-stacks.yml` is the product too, and forge renders
  it whole. `forge repos plan shared-validate` exits 1 where the committed file
  differs from forge's render, and `forge repos apply shared-validate` rewrites
  it. A hand edit is lost on the next apply, so a change goes into forge's CI
  blocks.
- `.github/workflows/fixtures.yml` runs both release workflows against
  `tests/fixtures/`, and the Go one's `stage: build`. It calls
  `validate-stacks.yml` with every stack that has a job, against
  `tests/fixtures/validate-stacks/`, and again with `main-caches-only`, which
  runs the warm and save jobs alone on main. The first call also names
  `tests/fixtures/validate-stacks/stack` as its stack smoke and its one image
  build. So the stack-smoke job starts that compose stack on the port its
  `smoke.env` names, curls it and runs its Playwright test. The image-build
  job builds its Dockerfile through `image-build.yml`'s `v1` release with no
  push. It passes `caller-workflow-file:
  fixtures.yml`, so this repository's own `validate.yml` runs never vouch for
  those jobs. It builds `tests/fixtures/image` through `image-build.yml` twice
  on each buildx driver, pushing to a fixture package on ghcr.io, which it
  prunes. A third call checks `ref` and `context-artifact`. It builds
  `tests/fixtures/docs` through `docs-deploy.yml`. On a branch it releases
  the same fixture through `static-site-release.yml` to ghcr.io, under a
  prefix, packages of the run attempt's own and a scratch tag prefix. A second
  call releases the same commit again, as a re-run does.
  `tests/static-site-release-against-ghcr.sh` then checks the tag, the
  manifests' version tag, the served image and that both calls name one
  release, and deletes the scratch tags. A last job deletes the attempt's
  packages whole. It runs each stack of
  `cross-platform.yml` against its project under
  `tests/fixtures/cross-platform/`. It pushes `tests/fixtures/webapp`'s deploy
  directory to ghcr.io through `webapp-deploy.yml`, and prunes the packages
  that leaves. On a branch it also runs both `finish` steps and the staged
  `upload` step against GitHub itself, through
  `tests/finish-release-against-github.sh`, on scratch tags it deletes. That
  job waits for `validate-stacks`, whose cancel jobs would stop it mid-write.
  Once that job passes, or on main where it skips, `delete-run-artifact.yml`
  deletes `staged-build`'s artifact and runs again with nothing left.
  `delete-run-artifact-left-no-copy` then fails where the run's unfiltered
  listing still holds a copy.
- On a branch, `fixtures.yml` also publishes `tests/fixtures/go` through
  `go-release-assets.yml` on a scratch tag, also after `validate-stacks`.
  `tests/go-release-assets-against-github.sh` then checks the release's assets,
  runs the Linux binary and deletes the release and its tag. A
  `delete-run-artifact.yml` call deletes the call's artifact, and
  `go-release-assets-left-no-artifact` fails where a copy remains.
- `fixtures.yml`'s `release-downloads` job runs
  `tests/release-downloads-through-mirror.sh` on an `X64` and an `ARM64`
  hosted runner. It runs every step whose `run` script names a github.com
  release URL, in every workflow but `validate.yml`.
  `tests/release-mirror-stub.py` stands in for the runner's `DOWNLOAD_MIRROR`,
  and a `curl` on PATH refuses each github.com release URL. A step passes where
  the mirror served every asset it fetched, as its architecture's build. So a
  new `run` step that downloads a github.com release past the mirror, or names
  one architecture, fails that job. A download from another host is outside
  its check, as the swift setup's swift.org archive is. A `uses:` step is never run there, so an action that
  downloads a pinned release itself, as goreleaser-action does, passes it
  unseen. Each such tool is downloaded by a `run` step instead. A step whose
  `if:` names `runner.os == 'macOS'` is passed over with a notice, as the
  swift job's XcodeGen install is. It runs on the hosted macOS image alone,
  which names no mirror, and a Linux runner cannot run what it installs.
- forge's tests cover `validate-stacks.yml`'s `already-passed` step against
  recorded API payloads, so this repository holds no bats suite for it.
- `.github/actions/cache-restore` and `cache-save` are composite actions that
  pull and push one tool's cache archive, with their shared shell in
  `.github/actions/cache-archives.bash`. A workflow here runs them from a
  checkout of this repository at `job.workflow_sha`, because a local action
  resolves from the workspace. The save logs in through
  `release/with-openbao-login`, so the checkout keeps that path too. Its
  `stage` input splits a save into a pack and a push in two jobs, handing the
  archive on as a run artifact through `actions/upload-artifact` and
  `actions/download-artifact`. The action pins both by major tag, as this
  repository pins every `actions/*` action. The scope's role and secret names
  are homelab's, in `host-deploys/ci_cache_scopes.py`, and
  `cache_push_login` is their one copy here. `fixtures.yml` runs both
  scripts through
  `tests/cache-actions-against-zot.sh` against a Zot in Docker and
  `tests/openbao-stub.py`. A job calling a reusable workflow can run no
  service container, so those jobs run the scripts themselves.
- `tests/*.bats` run single steps of the workflows, extracted from the YAML by
  step id. They run against scratch repositories, a bare repository standing
  in for `origin`, `tests/github-api-stub.py`, `tests/openbao-stub.py`, and a
  local pypiserver at the version the private index runs.
- `.github/workflows/release.yml` releases this repository. It calls
  `fixtures.yml`, then cuts a version through `go-semantic-release.yml` and
  moves the major tag.
- `.github/workflows/validate.yml`, `.pre-commit-config.yaml`,
  `release/with-openbao-login` and the lint configs are generated from shared
  templates. A hand edit is overwritten on the next regeneration.
  `image-build.yml`, `webapp-deploy.yml` and `static-site-release.yml` run
  `release/with-openbao-login` to read OpenBao.

## What breaks callers

Every caller pins `@v1`, so a merge to `main` that releases reaches all of them
on their next run.

- **Renaming, retyping or removing an input or output breaks every caller.**
  Release it with the subject `chore(release-major): …`, the one subject
  `.semrelrc` majors on. The major-tag job then moves `v2`, and `v1` stays
  where it was. `feat!:` is a minor here. Adding an input with a default breaks
  nothing.
- **A job's `permissions` can only narrow what the caller grants.** Asking for
  a scope the callers do not grant fails every caller's run before a job
  starts. The README tells a release workflow's callers to grant
  `contents: write` and nothing else, and `validate-stacks.yml`'s callers to
  grant `contents: read`, `actions: write`, `id-token: write` and
  `packages: read`. Its `image-build` job takes the last, to read each image's
  layer cache from ghcr.io.
  `image-build.yml` asks for no scope, so its job holds what the call grants,
  and a scope added to it would fail every call that lacks it.
  `delete-run-artifact.yml`'s callers grant `actions: write`.
  `go-release-assets.yml`'s callers grant `contents: write` and
  `id-token: write`, the second for `save-release-caches` alone.
  `static-site-release.yml` asks for no scope. Its callers grant
  `contents: write` and `id-token: write`, and `packages: write` for ghcr.io.
- **A job that needs a scope the release workflows' callers lack goes in a
  workflow of its own.** GitHub checks every job of a called workflow at
  startup, a job its inputs skip included. So one such job inside
  `go-semantic-release.yml` fails every caller, though only one stage uses it.
  `delete-run-artifact.yml` is that shape: the one call that deletes grants
  `actions: write`.
- **The repository must stay public.** A private repository's workflows can be
  called only from other private repositories.
- **`image-build.yml`, `webapp-deploy.yml` and `static-site-release.yml` fetch
  `release/with-openbao-login` by its path.** Each reads
  raw.githubusercontent.com at the commit the workflow runs from, which a
  public repository serves without a token. A
  commit that moves the script and leaves that path behind breaks every image
  build and deploy that reads OpenBao.
- **Renaming `webapp-deploy.yml`'s deploy job breaks every receiver that reads
  its name.** A deploy receiver gates on `Push the deploy directory`, so the
  name is as much an interface as an input. It releases as a major.
- **Caller-level `env` does not reach a called workflow.** Anything a workflow
  needs from the caller is an input.
- **A change reaches callers only through a release.** A regeneration commits
  as `chore(ci): …` and can rewrite a runner or a pin inside the product
  workflows. `.semrelrc` cuts a patch for `chore(ci)` as well as `fix`, so that
  rewrite moves `v1` instead of waiting on main for the next fix.

## A step that writes to the remote is gated on the `tip` step

Each workflow's `tip` step reads the branch on `origin`, and where it sets
`superseded`, the release step and `finish` skip. It sets it in these cases:

- A workflow file changed since, or the commit is off the branch. GitHub
  answers 403 to a `GITHUB_TOKEN` tag at a commit whose workflow files differ
  from the branch's.
- A newer push's release tag sits past the run's commit, so that release holds
  the commit already.
- In Python, the branch has moved and the release writes a version commit. The
  moved branch refuses that commit as non-fast-forward.

Otherwise a run releases its own commit, so a watcher of that commit finds it
in a version.

A new step that pushes, tags or creates a release takes the same condition.
Under `stage: publish`, the upload reads the `released` step's version, and
`released` skips where `tip` sets `superseded`. `stage: version` and
`stage: build` write nothing to the remote, so neither runs `tip`.
`go-release-assets.yml`'s `tip` reads the stream from the tag's part before its
version, so a newer tag of another stream never supersedes a run.
`image-build.yml` pushes an image and writes no tag or release, so it runs no
`tip` either. `static-site-release.yml` gates its image and manifests pushes
on `tip` as well as its tag, so a superseded run pushes nothing.
`webapp-deploy.yml` writes no git ref. Its deploy directory is
versioned by the commit, and a push refuses other bytes under a published
version.

`docs-deploy.yml`'s gh-pages push takes a narrower check instead. Its caller's
`paths` filter starts no run for a later push that skips the docs. A push
skipped because the branch moved would then never go out. So the step reads
the commit that `gh-pages` last published, from gh-deploy's commit message. It
skips only where GitHub's compare says that commit descends from its own. A
re-run of an older run therefore leaves newer docs in place.

A re-run finishing its own tag is not superseded. The step works that out from
where the tags sit, never from `GITHUB_RUN_ATTEMPT`. A re-run after a failed
gate is attempt 2 with no tag of its own.

## The `release-outcome:` line and the name of its step are read by programs

`Say what the release did` is the last step of the job that finishes a release.
Programs outside this repository find the job by that step's name and match the
line it prints, so a changed name or prefix ends their wait with no answer.
Several callers print the same line from a `release.yml` of their own. The
README lists which job speaks for each way of calling a workflow. A new path
through a workflow keeps to one job that runs the step.

## Never write the breaking-change trailer in a commit message

Those words, either number, colon or not, subject or body, cut a major release
here. The commit analyzer matches them unanchored against the raw message and
ORs the result with the configured major rules, so `.semrelrc` cannot stop it
and it majors even a `fix:` commit. It skips a message whose first line is not
a conventional commit header. The `conventional-pre-commit` hook requires that
header, so treat every commit here as one the analyzer reads.

A major moves `v2` and leaves `v1` behind, so every caller pinned `@v1` stops
receiving fixes, and nothing tells them. **The ban covers a commit that merely
discusses the trailer.** Name it some other way, "that marker", and never quote
it. The same holds for a pull request body, which becomes the merge commit.

## Pinning

Third-party actions are pinned to a commit, with the release as a trailing
comment. `actions/*` actions are pinned to their major tag. The tools those
actions would otherwise fetch are pinned in the workflows. Each bullet says
where its tool is pinned:

- semantic-release by the `VERSION` of `go-semantic-release.yml`'s `semrel-bin`
  step. That step downloads it by URL and checks it against the `SHA256_X64`
  or `SHA256_ARM64` beside it. Its four plugins are pinned by the `PLUGINS`
  rows of the same step, each with its version and a sha256 for each
  architecture, and again by `name@version` in the `semrel`
  step's `args`. The two move together. When they differ, the run fails,
  because the `semrel` step points `--plugin-resolver-endpoint` at a host that
  never resolves.
- goreleaser by the `VERSION` of `go-semantic-release.yml`'s "Download
  goreleaser" step, which checks each Linux build against its `SHA256_X64` or
  `SHA256_ARM64`. The step sits in the `goreleaser` job under the anchor
  `download-goreleaser`, and the `build` job runs it by that alias. The build
  job holds only `contents: read`, so it cannot share the goreleaser job. The
  `files` step lists the upload types of that goreleaser release, so a
  goreleaser bump checks them again.
- uv by the `uv_version` line of the "Download uv" step, which checks each
  Linux build against its `uv_sha256` or `uv_sha256_arm64`. Both Python
  workflows carry the same download step. forge sets `uv_version` in both, on
  each apply here, to the release the fleet library's `pinned-versions.json`
  pins as the uv-pre-commit hook's rev. A person moves both sha256 lines in
  both steps. A bump that leaves one behind fails that step in `fixtures.yml`.
  `cross-platform.yml` runs on macOS and Windows too, which that step does not
  download for. So it installs uv through setup-uv's `version`, which a
  regeneration rewrites from the toolchain declaration.
- uv in `docs-deploy.yml` by the `version:` on its setup-uv step. A
  regeneration rewrites that input to the declared uv, as it does in
  `validate.yml`, so the docs build follows the declaration with no commit
  by hand.
- python-semantic-release by `--from python-semantic-release==<version>` on
  the `uv tool run` line of `python-semantic-release.yml`'s release step. Its
  dependencies resolve fresh from PyPI on each run.
- twine by `--from twine==<version>` in `python-publish.yml`'s check step, and
  again in `cross-platform.yml`'s `python-build` job. The two move together.
- bats, bats-support and bats-assert by the `<name>_version` and
  `<name>_commit` lines of `cross-platform.yml`'s "Install bats and its
  helpers" step. A regeneration rewrites them from the toolchain declaration,
  as it rewrites the same lines in the generated `validate.yml`.
- BuildKit, for the `docker-container` driver, by the `image=` reference in
  `image-build.yml`'s setup-buildx-action `driver-opts`, by version and
  digest. The `docker` driver runs the BuildKit inside the runner's daemon.
- Pagefind, crane, flux and cosign by the `<TOOL>_VERSION` lines of
  `static-site-release.yml`'s install step, each with its `<TOOL>_SHA256_X64`
  and `<TOOL>_SHA256_ARM64`. A bump edits a tool's three lines together.
- uv in `static-site-release.yml` by the `version:` on its setup-uv step, which
  a regeneration rewrites as it does `docs-deploy.yml`'s.
- The Caddy image every static site's image is built on, by the
  `CADDY_IMAGE` of `static-site-release.yml`'s image step, by version and the
  digest of its index.
- ORAS by the `ORAS_VERSION` of `webapp-deploy.yml`'s `oras` step, which checks
  each Linux build against its `ORAS_SHA256_X64` or `ORAS_SHA256_ARM64`.
  `fixtures.yml` pushes and pulls through it on every branch push.

A pin moves only in a commit here. `fixtures.yml` runs both release workflows,
`docs-deploy.yml` and, on a branch, `static-site-release.yml` at their pins
before any caller sees them. It does not
run `python-publish.yml`. `partial-publish.bats` runs that workflow's build and upload steps with the uv
on PATH, not the pinned one. No test runs its `twine check` step. So try a new
twine by hand, on the files `uv build` writes for a real project:
`uv tool run --from twine==<version> twine check dist/*`. Try a new uv there
too, with its `build` and `publish`.

## Trusted Publishing stays in the caller

PyPI's Trusted Publishing cannot name a reusable workflow as the publisher. A
caller publishing to PyPI that way keeps its own publish job, reading
`released` and `tag` from `python-semantic-release.yml`. PyPI accepts a second
upload of an identical file, so that job's re-run finishes without
`--check-url`.

`python-publish.yml` serves an index that takes a username and password. Its
upload keeps `--check-url`. pypiserver answers 409 to a file it already holds,
so without it a publish that stopped partway can never be re-run.
`tests/partial-publish.bats` fails when the flag goes.

## Testing a change

The workflows run only on GitHub. `fixtures.yml` runs on every push to a branch
other than `main`, and `release.yml` runs it again on `main` before cutting a
version. A pull request also runs `validate.yml`, whose jactionlint checks each
local `uses:` call against the called workflow's inputs.

`image-build.yml`'s fixtures run on GitHub-hosted runners alone, because a
public repository never reaches a self-hosted one. So nothing here runs the
`docker` driver inside a user-namespaced runner pod, and a private caller's
first run is where that shows. Each `RUN` in `tests/fixtures/image/Dockerfile`
needs a secret that the rebuild call withholds, so the build itself fails
where a step missed the cache.

Their tools run locally against the fixtures:

- `semantic-release -v --noop version` from `tests/fixtures/python`, with
  the python-semantic-release the release step pins. The fixture's release group matches every
  branch, and no tag matches its own `tag_format`, so it always computes
  `fixture-v0.1.0`. `python-noop-outputs` fails when those outputs come back
  empty.
- `goreleaser release --snapshot --clean` in `tests/fixtures/go`, with
  the goreleaser `go-semantic-release.yml` pins. The snapshot uploads nothing.
- Each `run:` of `cross-platform.yml`, from its stack's directory under
  `tests/fixtures/cross-platform/`, with the step's `env:` set by hand.
  `yq '.jobs.<job>.steps[<n>].run'` prints one. Only the runner's own
  platform runs. The Python runs leave a `uv.lock`, a `.venv` and a `dist/`
  in the fixture, and none is committed.

The `semrel` step returns no version, and does not fail, on any exit code from
60 to 69. That covers both "no release needed" and a run off the release
branch. `goreleaser-snapshot` on a branch therefore proves the
`semver` job runs, and says nothing about the version it would cut.

`bats tests/` needs uv on PATH, from a shell or from the commit hook in a
linked worktree. `validate.yml` installs it before the hooks run.
`partial-publish.bats` runs the real uv and the pypiserver its `uv tool run`
line pins, which uv fetches from PyPI on its first run. Each suite that runs git
clears git's repository variables in `setup()`. `first-release-config.bats`
hands the `config` step a `uv` shim that runs `python3`, because finding a
Python is uv's part, and `fixtures.yml` covers it.
