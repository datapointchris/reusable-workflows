# reusable-workflows

The release, validation, image, docs, cross-platform test and deploy jobs every
repository needs, written once and called with `uses:`. These workflows ship:

- `python-semantic-release.yml` versions a Python project from its
  conventional commits. It tags the version and creates the GitHub release.
- `python-publish.yml` builds that release at its tag and uploads it to a
  package index that takes a username and password. A re-run skips the files
  the index already holds.
- `go-semantic-release.yml` tags a version from the conventional commits and
  creates the GitHub release. It reads no language, so a repository that ships
  only a tag calls it too. On request it builds Go binaries and primes the Go
  module proxy. Called in stages, it builds them beside the caller's gate and
  publishes only once the gate passes.
- `go-release-assets.yml` builds a Go program for each platform and publishes
  the archives as the release of a tag the caller worked out, such as
  `cli/v1.2.3`.
- `cross-platform.yml` runs a Go, Python or bash library's suite on each
  operating system and language version the caller names. Beside it, it
  cross-compiles Go, and builds and import-checks a Python package.
- `docs-deploy.yml` builds a MkDocs site under a pinned uv and uploads it as
  the `site` artifact. On request it also pushes the site to the `gh-pages`
  branch.
- `static-site-release.yml` releases a static site as an image that serves it
  with Caddy and a Pagefind index of its own, and as signed manifests that
  Flux applies.
- `validate-stacks.yml` runs a repository's CI from the stacks, components and
  hooks its `validate.yml` passes in: one job per stack, the pre-commit hooks,
  and a scan for findings the change adds. forge renders it from the same
  blocks it renders each repository's own `validate.yml` from.
- `image-build.yml` builds a Docker image with buildx. A publishing call
  pushes it and writes its layer cache to the registry. Any other call reads
  that cache, and can hand the image to the caller's next job as an artifact.
- `webapp-deploy.yml` ships a web app's release to its host. It pushes the
  app's compose file with each image pinned by digest, or sends a deploy
  webhook the release again with no new commit.
- `delete-run-artifact.yml` deletes an artifact from the caller's run once
  the jobs that read it are done, so it lives minutes rather than its
  retention.
- The `cache-restore` and `cache-save` actions under `.github/actions/` pull
  and push one tool's cache directory as an archive in an OCI registry. The
  workflows here call them where the caller names a cache registry.

Copied into each repository, a workflow changes one repository at a time.
Called by reference, as these are, one release here reaches every caller on its
next run. The caller's `release.yml` stays its own file.

Each workflow's inputs and outputs are described in the file itself, under
`on.workflow_call`.

## Starting from scratch

A repository with no release workflow writes one file:

```yaml
# .github/workflows/release.yml
name: Release

on:
  push:
    branches: [main]                 # every push to main is a release candidate

permissions:
  contents: read                     # every job starts read-only and widens its own

concurrency:
  group: release-${{ github.ref }}   # one release at a time on this branch
  cancel-in-progress: false          # a canceled release can leave a tag with no release

jobs:
  validate:
    uses: ./.github/workflows/validate.yml   # the gate: CI passes before anything is cut

  release:
    needs: validate
    uses: datapointchris/reusable-workflows/.github/workflows/python-semantic-release.yml@v1
    permissions:
      contents: write                # the most a called job can hold is what this grants
```

Then it pushes the file and watches the first run:

```bash
git add .github/workflows/release.yml           # a new file, so git must track it first
git commit -m "ci: release from main" -- .github/workflows/release.yml
git push origin main                            # the push to main is the trigger
gh run list --workflow release.yml --limit 1    # validate, then release, on that commit
gh release view                                 # proves it: the tag cut, with its notes
```

A Go module, or a repository that ships only a tag, names
`go-semantic-release.yml` instead. Its section below shows that call.

`validate` calls the repository's own CI workflow. That workflow needs
`workflow_call` among its triggers. Once a release job calls it, it needs no
push trigger on main of its own. With one, every job runs twice for each push.

In a repository with no release tag yet, that first run cuts a version whatever
its commits say, a `ci:` commit alone included. Python gets 0.0.0 when no commit
calls for more. Go gets 1.0.0, or 0.1.0 under
`allow-initial-development-versions`. To see the version before it is cut, run
the workflow once with `noop: true` for Python or `dry: true` for Go.

After that first release, a push whose commits call for no version cuts nothing.
The run stays green, and `gh release view` shows the previous release.

## Which workflow answers which question

| Ask | Surface | Reads |
| --- | --- | --- |
| What version does this Python project get next | `python-semantic-release.yml` | the caller's `[tool.semantic_release]` table |
| How does the release reach an index that takes a password | `python-publish.yml` | `released` and `tag` from `python-semantic-release.yml` |
| How does the release reach PyPI through Trusted Publishing | a `publish` job in the caller | the same two outputs |
| Why did a re-run of a half-finished upload pass | `python-publish.yml`'s `check-url` | the files the index already holds |
| What version does this Go module, or tag-only repository, get next | `go-semantic-release.yml` | the caller's `.semrelrc`, when there is one |
| Where are this release's binaries | `goreleaser: true` | `.goreleaser.yaml` in `directory` |
| How do the binaries build while the tests run, and publish only once they pass | `stage: version`, `build`, then `publish` | the `version` and `artifact` outputs |
| Where are the binaries of a tag with a prefix, such as `cli/v1.2.3` | `go-release-assets.yml` | the `tag` the caller's own version job worked out |
| How does a release build start from the last release's compiled packages | `go-release-assets.yml`'s `cache-registry` | the release scope's Go build cache, which only `save-release-caches` writes |
| How does a binary embed a web page built at release | `node-version-file: web/.nvmrc` | the before hooks in `.goreleaser.yaml` |
| Why does `go install <module>@latest` install the last version | `prime-module-proxy: true` | `go.mod` at the repository root |
| Why does a `fix:` on a 0.x project cut 1.0.0 | `allow-initial-development-versions: true` | the commits since the last release |
| What would this run cut, without cutting it | `noop: true` for Python, `dry: true` for Go | the same commits and configuration |
| What did this green run do | the line `Say what the release did` prints | the version cut, or the step that left it to a newer push |
| Why did a run on a moved branch cut nothing | the run's notice | the branch and the release tags on `origin` |
| Why did a Go release pass after a GitHub 5xx in its log | the `semrel` step's four attempts | the tags on `origin` before each retry |
| Why did a Python release pass after a GitHub 5xx in its log | the `release` step's three retries | the tag the failed attempt made in the checkout |
| Why did the job go red after the tag was pushed | re-run the failed jobs | the tag the failed attempt pushed |
| Does this library's suite pass on macOS, Windows and its language floor | `cross-platform.yml` | the caller's `os` and version lists |
| Does a core module import without the extras | `cross-platform.yml`'s `core-modules` | the package installed alone at the floor |
| How does a docs site reach the docs hub | `docs-deploy.yml`, `deploy-target: artifact` | the `site` artifact in the caller's run |
| How does a docs site reach GitHub Pages | `deploy-target: gh-pages` | `mkdocs.yml` in `directory`, on the default branch |
| Why did a docs run push nothing to GitHub Pages | the gh-pages step's notice | the commit `gh-pages` last published |
| How does a static site reach a cluster as an image of its own | `static-site-release.yml` | the built site, and the caller's `registry-path` |
| What version does this site get next | `static-site-release.yml`'s version step | the first-parent commits on the release branch |
| How does a hub's search take in a site served under a prefix | the site's bundle at `<prefix>pagefind/` | the site alone, indexed by Pagefind in its release |
| Which checks does this repository's CI run | `validate-stacks.yml` | `stacks`, `components` and `hooks` from the caller's `validate.yml` |
| Why did a push to main skip every job but one | `validate-stacks.yml`'s `already-passed` | the caller's passed runs on that tree, found by `caller-workflow-file` |
| How does a self-hosted job start from main's caches | `validate-stacks.yml`'s `cache-registry` | the main scope's archives, which only a call setting `main-caches-only` writes |
| Why did a job run cold | the restore's line in the job summary | the archive's manifest and layer in the registry |
| How does an image build on a runner that refuses a privileged container | `image-build.yml` on the `docker` driver | the runner's own Docker daemon |
| Why does an image build on an empty runner take its layers from the cache | `image-build.yml`'s `cache-ref` | the cache the last push wrote |
| How does the next job run an image that was not pushed | `image-build.yml`'s `upload-image`, then its `artifact` output | `image.tar` in that artifact |
| How does a build read a password it needs, or push to a registry that takes one | `openbao-build-secrets`, `openbao-registry-password` | OpenBao, as the caller's role |
| How does a web app's host get the images this run built | `webapp-deploy.yml` with `mode: deploy` | the compose file, and each image's digest or tag |
| How is a web app's release deployed again with no new commit | `webapp-deploy.yml` with `mode: redeploy` | the newest finished run of the release workflow at the commit |
| How does an artifact go once its last reader is done, rather than at its retention | `delete-run-artifact.yml`, needing every reader | the caller's run's artifacts under that name |
| Why did a deletion pass and delete nothing | its notice, and `deleted` at 0 | the run's artifacts, which an earlier attempt deleted |

## The caller keeps the permissions, the concurrency group, the gate and the runner

The called jobs run on the caller's runners, against the caller's checkout.

- **`permissions: contents: write` on the calling job.** A called workflow can
  only narrow the permissions its caller grants. Both release workflows commit
  or tag. Grant that scope and nothing else. A job asking for a scope the
  caller does not grant fails before it starts. `python-publish.yml` only reads
  the repository, so its calling job grants nothing beyond `contents: read`.
  `docs-deploy.yml` asks for no scope itself. Under `deploy-target: gh-pages`
  it pushes a branch, so that calling job grants `contents: write`. Under
  `artifact` it only reads.
  `validate-stacks.yml`'s calling job grants `contents: read`,
  `actions: write`, `id-token: write` and `packages: read`. Its cancel jobs
  cancel the run once a job fails, and `already-passed` reads earlier runs.
  `save-main-caches` mints the OIDC token it logs in to OpenBao with, and
  deletes the artifacts it pushed. `image-build` reads each image's layer
  cache from ghcr.io. GitHub checks both jobs' permissions at startup even
  where they skip, so every caller grants them.
  `image-build.yml` asks for no scope, so its job holds what the call grants.
  Its section says which scope a push, a private pull and an OpenBao read each
  need. `delete-run-artifact.yml`'s calling job grants `actions: write`,
  which deleting an artifact takes, and nothing else.
  `go-release-assets.yml`'s calling job grants `contents: write` and
  `id-token: write`. Its `save-release-caches` job takes the second, and
  GitHub checks that job's grant at startup even where it skips.
  `static-site-release.yml` asks for no scope. Its calling job grants
  `contents: write` for the tag and `id-token: write` for OpenBao or a keyless
  signature, plus `packages: write` where it pushes to ghcr.io.

- **The `concurrency` group**, at the top of the calling workflow. There it
  covers the publish job beside the release as well. `validate-stacks.yml` is
  the exception: it carries its own group, so its caller carries none.
- **The gate.** `needs:` on the calling job is what keeps an untested commit
  from being released.
- **The runner.** The `runs-on` input takes JSON, so a self-hosted pool is
  named by its labels: `runs-on: '["self-hosted","<label>"]'` under `with:`. A
  single label is a JSON string inside the YAML one, quotes included, the way
  the input's `default` writes it. That default is a GitHub-hosted Ubuntu
  runner. `validate-stacks.yml` takes the same JSON in `runs-on`, with no
  default.

Caller-level `env` does not reach a called workflow. Everything a workflow
takes from the caller arrives as an input.

## `python-semantic-release.yml` — a Python project versioned from its commits, configured by its own pyproject

```yaml
    with:
      directory: packages/app                  # where pyproject.toml sits; the root by default
      runs-on: '["self-hosted","<label>"]'     # a pool, as JSON
      noop: true                               # a trial: writes nothing, outputs still carry the release
```

Everything but those inputs comes from the caller's `[tool.semantic_release]`
table. A table naming files to stamp, through `version_toml` or
`version_variables`, gets the version written into them. That change is
committed, and the tag goes on the commit. A caller whose version is read from
the tag stamps no file. Its release tags the caller's own commit and writes no
commit.

The release body is the changelog, built from the same commits. No
`CHANGELOG.md` is written or tracked.

A first release's notes read "Initial Release". Otherwise they would list every
commit in the history with its body. GitHub refuses a release body over 125,000
characters. A caller wanting the full list sets `mask_initial_release = false`
under `[tool.semantic_release.changelog.default_templates]`. A key the caller
sets always wins over the workflow's default.

The step that reads the table and python-semantic-release both run under a
pinned uv. uv downloads Python 3.11 or later when the runner has none, so a
self-hosted runner needs no Python. It needs no Docker either. uv is pinned for
Linux on `X64` and `ARM64`, as `runner.arch` names them. Any other architecture
fails the run with `no uv build is pinned`.

## `python-publish.yml` — the release uploaded to an index that takes a password, finishable by a re-run

The publish is a job of its own beside the release, so the index credentials
reach its steps alone. It sits in the same workflow as the release. A tag
pushed with `GITHUB_TOKEN` starts no other workflow run, so a publish keyed on
`release: published` or `push: tags` never fires.

```yaml
  publish:
    needs: release
    if: needs.release.outputs.released == 'true'   # a run that cut nothing publishes nothing
    uses: datapointchris/reusable-workflows/.github/workflows/python-publish.yml@v1
    with:
      tag: ${{ needs.release.outputs.tag }}        # built at the tag, never the branch, which may have moved
      publish-url: https://<index>/                # the upload endpoint
      check-url: https://<index>/simple/           # where it reads the files the index already holds
      packages: app app-cli                        # workspace members; empty builds the root project
      artifacts: wheels-*                          # files an earlier job in the run built, uploaded too
    secrets:
      username: ${{ secrets.INDEX_USERNAME }}
      password: ${{ secrets.INDEX_PASSWORD }}
```

It runs `uv build`, then `twine check`, then `uv publish`. An index such as
pypiserver answers 409 to a file it already holds, and uv stops there. So a
publish that failed after its first file could never be re-run. `check-url`
has uv skip each file the index already holds with the same hash, and upload
the rest. Re-running the failed job finishes the version.

The skip needs the rebuilt file to match the uploaded one byte for byte.
hatchling builds reproducibly, and a re-run builds the same tag. A file of the
same name with different bytes still fails the upload.

## Publishing to PyPI through Trusted Publishing stays in the caller, because a Trusted Publisher cannot name a reusable workflow

PyPI's Trusted Publishing names the workflow file that uploads, and it cannot
name a reusable workflow. So that upload runs in a job of the caller's own,
reading this workflow's outputs. PyPI accepts a second upload of an identical
file, so a re-run of that job finishes too.

```yaml
  publish:
    needs: release
    if: needs.release.outputs.released == 'true'
    runs-on: ubuntu-latest
    environment: pypi
    permissions:
      id-token: write                            # Trusted Publishing's credential, held by this job alone
    steps:
      - uses: actions/checkout@v7
        with:
          ref: ${{ needs.release.outputs.tag }}    # the tag, never the branch, which may have moved
      - uses: astral-sh/setup-uv@<commit>          # a third-party action, pinned to a commit
      - run: uv build
      - run: uv publish
```

## `go-semantic-release.yml` — a tag from the commits for any repository, with Go's build and proxy on request

```yaml
  release:
    needs: validate
    uses: datapointchris/reusable-workflows/.github/workflows/go-semantic-release.yml@v1
    permissions:
      contents: write
    with:
      goreleaser: true                           # build from .goreleaser.yaml, upload to the release
      prime-module-proxy: true                   # fetch the version through proxy.golang.org
      allow-initial-development-versions: true   # keep 0.x on 0.x
```

It reads the caller's `.semrelrc` when there is one. The `version` output
carries the version cut, with no leading `v`. It is empty when the commits
since the last release call for none.

It tags the commit the run was started for, never the branch's tip. A push
landing mid-run is never released without passing the caller's gate.

- `goreleaser` builds the tag just cut rather than the branch, which may have
  moved since.
- `prime-module-proxy` closes a gap. Until the proxy has the tag, `go install
  <module>@latest` installs the previous version and exits 0. The fetch is its
  own job, so a failed fetch leaves goreleaser running. The run still goes red,
  and re-running the failed job retries the fetch.
- `prime-module-proxy` refuses a `directory` other than the root, before
  checkout. A module in a subdirectory resolves only from a `<dir>/vX.Y.Z` tag,
  and this workflow cuts the root's `vX.Y.Z`.
- `allow-initial-development-versions` keeps a 0.x version on 0.x. Without it,
  the next commit of any type cuts 1.0.0.
- `node-version-file` sets up Node in goreleaser's job, at the version the
  named file gives. `.goreleaser.yaml`'s `before` hooks can then build a web
  page for the binary to embed. Left empty, the job sets up no Node.

The runner must be Linux on `X64` or `ARM64`. semantic-release, its plugins and
goreleaser are downloaded for that architecture.

go-semantic-release's analyzer majors a release on the breaking-change marker
anywhere in a commit message whose first line is a conventional commit header.
A caller's `.semrelrc` cannot switch that off. Under any other first line, such
as GitHub's default `Merge pull request #1 from …`, it ignores the marker. A
major on a Go module with no `/vN` path strands every `go install …@latest`.
So the guard is a commit hook refusing the marker, before the commit reaches
main.

## `stage` — the binaries built while the tests run, and published only once they pass

Called whole, the workflow waits on the caller's gate, then builds and uploads
in one goreleaser job. So every build waits on the tests. Called in three
stages, only the publish waits:

```yaml
  version:                                     # semantic-release works out the version, publishing nothing
    uses: datapointchris/reusable-workflows/.github/workflows/go-semantic-release.yml@v1
    permissions:
      contents: write                          # GitHub checks every job's grant at startup, skipped or not
    with:
      stage: version

  build:
    needs: version                             # beside validate, not after it
    if: needs.version.outputs.version != ''
    uses: datapointchris/reusable-workflows/.github/workflows/go-semantic-release.yml@v1
    permissions:
      contents: write                          # the same grant, and the build job narrows itself to read
    with:
      stage: build
      version: ${{ needs.version.outputs.version }}
      goreleaser: true

  publish:
    needs: [validate, version, build]          # the gate: nothing is cut until validate passes
    uses: datapointchris/reusable-workflows/.github/workflows/go-semantic-release.yml@v1
    permissions:
      contents: write
    with:
      stage: publish
      version: ${{ needs.version.outputs.version }}
      goreleaser: true
```

- **`version` writes nothing.** A gate failing beside it leaves no tag and no
  release. On a commit that already carries a release tag, as on a re-run or a
  dispatch, it returns that tag's version.
- **`build` tags the version in its own checkout and never pushes it.**
  goreleaser runs `release --skip=publish` there. The files goreleaser's
  release would upload go into the artifact the `artifact` output names, beside
  `release-assets.tsv`, which maps each asset's name to its file. A
  `.goreleaser.yaml` with a `release:` block is refused, because publish
  uploads the files itself and applies none of that block.
- **`publish` keeps every guard of a whole release.** A newer push that changed
  a workflow file takes the release, a commit that a newer release already
  holds is left alone, a re-run finishes a tag a failed attempt
  pushed, `dry` cuts nothing, and `prime-module-proxy` primes the proxy. It
  uploads each kept file the release lacks, so re-running it finishes an upload
  that stopped partway.
- **`publish` works the version out again, and cuts it before comparing it with
  the one `build` built.** Where the two differ, the job fails and uploads
  nothing, but the tag and the release already exist. So a caller that sets
  `allow-initial-development-versions` sets it on both the version and publish
  calls.
- **Every call grants `contents: write`.** GitHub refuses a run at startup
  when any job of a called workflow asks more than its caller grants, even a
  job its stage skips. The build job asks only `contents: read`, so the code
  it builds before the gate passes holds a token that cannot write.
- **A job of the caller's own reads the build** with `actions/download-artifact`
  and `name: ${{ needs.build.outputs.artifact }}`. An image that carries the
  release's binary takes it there, and pushes under its commit until publish
  has cut the version.

A failed gate throws away the build that ran beside it. The artifact lasts a
day. After that, re-run all the jobs rather than the failed ones, so `build`
keeps the files again. A caller that calls `delete-run-artifact.yml` once
publish passes holds the artifact for minutes rather than that day.

## `go-release-assets.yml` — a Go program built for each platform and published as the release of a tag the caller worked out

A repository releasing more than one program versions each on a tag stream of
its own, such as `cli/v1.2.3`, with a tool such as svu. go-semantic-release
cuts only the root's `vX.Y.Z`. So the caller's version job works out the tag,
and this call builds and publishes it:

```yaml
  cli-release:
    needs: [validate, version]                 # the gate, and the job that worked out the tag
    if: needs.version.outputs.tag != ''
    uses: datapointchris/reusable-workflows/.github/workflows/go-release-assets.yml@v1
    permissions:
      contents: write                          # the release, and the tag publishing creates
      id-token: write                          # save-release-caches', checked at startup even where it skips
    with:
      tag: ${{ needs.version.outputs.tag }}            # cli/v1.2.3, or v1.2.3
      previous: ${{ needs.version.outputs.previous }}  # the notes list the commits since it
      name: <program>
      directory: cli                           # where go.mod is
      version-variable: github.com/<owner>/<repo>/cli/internal/cli.version
      runs-on: '["self-hosted","<label>"]'
      cache-registry: <host:port>              # from a repository variable; left out on a GitHub-hosted runner

  delete-release-artifact:
    needs: cli-release
    uses: datapointchris/reusable-workflows/.github/workflows/delete-run-artifact.yml@v1
    permissions:
      actions: write
    with:
      artifact: ${{ needs.cli-release.outputs.artifact }}
      runs-on: '["self-hosted","<label>"]'
```

- **Each target builds one archive**, `<name>_<version>_<os>_<arch>.tar.gz`,
  with the version's `v` dropped and every binary at its root. `checksums.txt`
  lists each archive's sha256. A self-updater matches an asset to a machine by
  the OS and arch between underscores, and finds the sums file by `checksum`
  in its name.
- **Each binary is built with CGO off and `-trimpath`.** The linker sets
  `version-variable` to the tag's version, `v` included, then applies
  `ldflags`.
- **The release is created as a draft, takes every asset, and is published
  last.** Publishing is when GitHub creates the tag, at the run's commit. So a
  build or upload that fails leaves no tag, and the caller's next run cuts the
  same version again.
- **Re-running the publish job finishes a release.** An attempt that finds the
  release published uploads only the assets it lacks. One that finds a draft an
  earlier attempt left deletes it and starts over. Four attempts run, 15, 30
  and 60 seconds apart.
- **`publish` carries the release workflows' `tip` step.** A run the branch has
  moved past releases its own commit. It leaves the release to the newer push
  where a workflow file changed since, the commit is off the branch, or a newer
  tag of the same stream holds the commit. The stream is the tag's part before
  its version, so a `cli/v*` tag never supersedes a `v*` one.
- **Latest goes to the newest tag of its stream, where `latest` is true.** A
  repository whose updater reads one stream passes `latest: false` on the other
  stream's call. A prerelease is never Latest.
- **The notes list the commits since `previous` under `notes-paths`**, which
  defaults to `directory`, with a link comparing the two tags. GitHub's
  generated notes would list every stream's merged pull requests.
- **The `artifact` output names one artifact holding every archive.** `publish`
  merges each target's artifact into it. The caller deletes it with
  `delete-run-artifact.yml`, whose job alone grants `actions: write`.
- **`cache-registry` restores the release scope's Go build cache into each
  build.** On `main`, `save-release-caches` builds every target into that cache
  and saves it. It is the only job holding `id-token: write`, which the save's
  login takes, and `publish` does not wait on it. Left empty, no job reads or
  writes a cache. setup-go's own cache stays off either way, because an entry
  another run wrote could reach the release.
- **The caller's version job says where no version was due.** This call is
  skipped then, so that job prints `release-outcome: nothing to release` from a
  step of its own named `Say what the release did`.

## `validate-stacks.yml` — a repository's CI, run from the facts its `validate.yml` passes in

```yaml
# .github/workflows/validate.yml
name: CI
# already-passed reads the sha a pull request's run tested from its title
run-name: ${{ github.event_name == 'pull_request' && format('{0} (tests {1})', github.event.pull_request.title, github.sha) || '' }}

on:
  push:
    branches: [main]                 # only this push run fills main's caches
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
  workflow_call:                     # a release calls it as its gate

permissions:
  contents: read

jobs:
  validate:
    # The release validates main, so this workflow's own push run skips it.
    if: ${{ !(github.event_name == 'push' && contains(github.workflow_ref, '/.github/workflows/validate.yml@')) }}
    uses: datapointchris/reusable-workflows/.github/workflows/validate-stacks.yml@v1
    permissions:
      actions: write                 # the cancel jobs; already-passed reads runs
      contents: read
      id-token: write                # save-main-caches, checked at startup even where it skips
      packages: read                 # image-build's cache read, checked at startup the same way
    with:
      stacks: '["go", "docker"]'
      components: '{"go": [{"dir": "api"}, {"dir": "worker"}]}'
      hooks: '["check-yaml", "gofumpt", "golangci-lint"]'
      stack-smoke: '{"compose-file": "docker-compose.dev.yml", "env-files": "tests/testing.env", "playwright": "web"}'
      image-builds: '[{"image": "ghcr.io/owner/api", "target": "production", "cache-ref": "ghcr.io/owner/api:buildcache"}]'
      runs-on: '["self-hosted", "private-ci", "daemon-free"]'
      docker-runs-on: '["self-hosted", "private-ci", "docker"]'
      cache-registry: ${{ vars.HOMELAB_REGISTRY }}   # left out on a GitHub-hosted runner

  # Only this workflow's own push run on main calls for the caches, so a
  # release calling this workflow never waits for them.
  main-caches:
    if: ${{ github.event_name == 'push' && contains(github.workflow_ref, '/.github/workflows/validate.yml@') && github.ref == 'refs/heads/main' }}
    uses: datapointchris/reusable-workflows/.github/workflows/validate-stacks.yml@v1
    permissions:
      actions: write
      contents: read
      id-token: write
      packages: read
    with:
      stacks: '["go", "docker"]'
      components: '{"go": [{"dir": "api"}, {"dir": "worker"}]}'
      hooks: '["check-yaml", "gofumpt", "golangci-lint"]'
      runs-on: '["self-hosted", "private-ci", "daemon-free"]'
      cache-registry: ${{ vars.HOMELAB_REGISTRY }}
      main-caches-only: true
```

Each input but `main-caches-only` is a string, because a called workflow takes
no list. So every list arrives as JSON.

- **`caller-workflow-file` names the caller's own file, `validate.yml` by
  default.** The concurrency group and `already-passed` both find the caller's
  runs by that name. A caller whose pull request runs are not these jobs, such
  as this repository's fixtures, names its own file.
- **The `run-name` records what a pull request's run tested.** That run checks
  out the pull request merged into its base. `already-passed` reads that
  merge's sha from the end of the run's title. Without it, a push to main runs
  every job again.
- **Each stack's job is a matrix over that stack's components.** A component's
  job keeps the name a repository's own `validate.yml` gives it, such as
  `Go tests and vulnerabilities in api`.
- **docker runs no job.** In the hooks job, it installs Docker Compose for the
  hooks that parse compose files.
- **`stack-smoke` drives the caller's dev stack.** Its `compose-file` names the
  stack's compose file from the repository root. Its optional `env-files`
  names env files from the root, separated by commas, which Compose reads as
  `COMPOSE_ENV_FILES`. The job installs the pinned Docker Compose and runs
  `docker compose up --build --wait`, so every service is built, started and
  healthy before anything else runs. Then it runs the optional `command` under
  bash. Then it runs the optional `playwright` directory's suite in
  `mcr.microsoft.com/playwright`, on the runner's network. The image's release
  is the one that the directory's `package-lock.json` locks, or the workspace
  root's where the directory has none. `npm ci --strict-allow-scripts` installs
  from that lock's directory. It prints the stack's logs on any end but a
  cancel. Each step has a limit of its own, so a hung step fails and the logs
  still print. The stack stops with the job, because each job has a Docker
  daemon of its own.
- **`image-builds` lists images the caller's release builds, and each one
  builds without a push.** The `image-build` job is a matrix over the list.
  Each entry calls `image-build.yml@v1`, the release every release job calls,
  with `push: false`. Each entry's `image` names the path the release pushes
  to, whose cache the build reads. `context`, `file`, `target`, `platforms`,
  `cache-ref` and `build-args` are `image-build.yml`'s inputs. `platforms`
  defaults to `linux/amd64`, as `image-build.yml`'s does. So a broken
  Dockerfile fails the pull request rather than the release.
- **`docker-runs-on` names the labels for `stack-smoke` and `image-build`**,
  the two jobs that need a Docker daemon. Empty takes `runs-on`.
- **A swift component runs on its own `runs-on`, or on the `runs-on` input
  where it names none.** An app's directory holds an XcodeGen `project.yml`.
  Its job generates the Xcode project and runs `xcodebuild test` on the scheme
  named as the project, on an iPhone simulator of the newest iOS the Xcode
  offers. XcodeGen and xcodebuild run on macOS alone, so an app's component
  names a macOS `runs-on`. A package's directory holds `Package.swift`, and
  its job runs `swift test`. A package listed twice, once with a macOS
  `runs-on` and once without, is tested on both. `swift test` compiles no
  code under `#if os(iOS)`. So where `Package.swift` declares iOS, the macOS
  job also runs `xcodebuild build` for the iOS Simulator. It builds the
  `<name>-Package` scheme where the package has several products, and
  otherwise the package's own. Each swift job's name ends
  with its runner. In the hooks job, swift installs swift.org's Swift for the
  swift-format hook.
- **The hooks job runs every hook in one step**, each in a log group of its
  own. A failed hook gets an annotation naming it. The tflint hooks run in a
  second step, the only one with `GITHUB_TOKEN` in its environment. The
  checkout still keeps the job's token in `.git/config` for every step.
- **A component's own `runs-on` replaces the input for that component's
  jobs.** `hooks-runs-on` names the labels for the jobs that start no
  container: `already-passed`, the hooks job, `added-findings`,
  `warm-main-caches`, `save-main-caches` and each cancel job.
- **`cache-registry` restores the main scope's caches into each job whose
  tools keep one.** Each job restores what its tools read: uv for python,
  Go's build and module caches for go, and pre-commit, uv and the Go caches
  for the hooks job. A
  pull request's job reads main's archives and writes none back. A miss runs
  the job cold. Left empty, as on a GitHub-hosted runner, nothing restores.
- **`warm-main-caches` and `save-main-caches` write the main scope's archives
  on main, in a call that sets `main-caches-only`.** Every other job skips
  that call, and neither of those runs in any other call. So a release behind
  the validation never waits for the caches. The caller makes the call from a
  job of its own, only on its own push run on main. `already-passed` leaves
  that job out of a pull request's run, where it skips. The call takes a
  concurrency group of its own, so it never waits for the validation beside
  it. The warm job restores, builds each Go component and
  compiles its tests, syncs each Python component, installs each hook's
  environment, and packs each archive as a run artifact. A component that
  fails leaves the next to fill its part. It holds `contents: read` alone,
  because it runs the repository's dependencies and hooks. The save job then
  checks out only the cache actions, pushes each artifact and deletes it. It
  alone holds `id-token: write`, because any step of a job can mint the token
  that job holds. A failed save leaves main's archive as it was and fails
  nothing.
- **A repository's custom jobs stay in its own `validate.yml`.** No input
  carries them.
- **Every Go build runs with `GOFLAGS=-trimpath`**, so a build cache restored
  on another runner finds the same keys.

## `cache-restore` and `cache-save` — one tool's cache directory kept as an archive in an OCI registry

```yaml
# a job inside one of this repository's workflows
- uses: actions/checkout@v7
  with:
    repository: ${{ job.workflow_repository }}
    ref: ${{ job.workflow_sha }}
    path: .reusable-workflows
    persist-credentials: false

- uses: ./.reusable-workflows/.github/actions/cache-restore
  with:
    registry: ${{ inputs.cache-registry }}   # host:port over plain HTTP, or https://
    scope: main                              # main or release
    tool: go-build                           # go-build, go-mod, golangci-lint, uv or pre-commit
```

- **A workflow here checks the actions out at its own commit.** A local action
  resolves from the workspace, and `job.workflow_sha` keeps the actions at the
  release the caller pinned.
- **Each archive is `ci-cache/<repo>/<scope>/<tool>` in the registry**, an OCI
  image manifest with one zstd tar layer of the directory's contents. A build
  cache's tag is its scope, and each save rewrites it. A module cache's tag is
  a hash of the lock files tracked in the caller's checkout, so a new lock
  starts a new archive.
- **The restore downloads the layer whole and checks its digest before it
  unpacks.** The tree unpacks beside `<directory>/<tool>` and renames into
  place once whole. The tool's variable, such as `GOCACHE`, then points there
  for the rest of the job. The restore gives up after 180 s.
- **The restore refuses a pre-commit archive that holds an ELF binary built
  for another machine**, so the job runs cold. pre-commit reuses an installed
  environment without running it first. Each hook that runs a foreign binary
  then fails with an exec format error. The refused tree never reaches the
  tool's directory, so main's next save writes a native archive over it under
  the same tag. The check reads the header of each executable, `.so` and
  `.node` file in an environment (`<lang>env-*`), and leaves the hook repos'
  clones alone, because their source is the same on every machine. On a
  runner other than x86_64 or aarch64, it passes every tree.
- **Every failed restore leaves the tool a directory of the job's own and
  passes**, so the job runs cold. A link at the tool's path is removed, and
  the directory is made where it is missing. A directory already there keeps
  what the job wrote in it. The pull login is the two files that
  `CI_CACHE_PULL_USERNAME_FILE` and `CI_CACHE_PULL_PASSWORD_FILE` name. Where
  either is missing, the registry is read with no login.
- **The save logs in to OpenBao as `<repo>-ci-cache-<scope>`** through
  `release/with-openbao-login`, which needs `BAO_ADDR` and the job's
  `id-token: write`. It pushes each blob the registry lacks, then moves the
  tag. It gives up after 120 s. A refused login, an empty directory and a link
  push nothing, and none fails the step.
- **`stage: pack` and `stage: push` split a save across two jobs**, so the job
  that runs the tools filling a cache never holds the push login. The pack
  uploads the archive as a run artifact with one day's retention. The push
  downloads it, pushes it and deletes it, so its job needs `actions: write`.
  Left empty, one step packs and pushes.
- **Each writes one line to the job summary**: a hit, no archive, unreadable,
  foreign, packed, saved, empty or refused. A hit, a pack or a save also gives the size
  and the seconds it took. The `state` output carries the same word.

`tests/cache-actions-against-zot.sh` runs both scripts against a Zot in
Docker, with `tests/openbao-stub.py` standing in for OpenBao.

## `cross-platform.yml` — a library's suite on each operating system and language version it claims

A library calls it from a `cross-platform.yml` of its own, which its
`release.yml` gates on beside `validate`:

```yaml
# .github/workflows/cross-platform.yml
name: "Cross-platform: Windows, Python 3.11, packaging"

on:
  pull_request:
  workflow_call:                               # release.yml calls this on every push to main

permissions:
  contents: read

jobs:
  cross-platform:
    uses: datapointchris/reusable-workflows/.github/workflows/cross-platform.yml@v1
    with:
      stack: python
      os: '["ubuntu-26.04","windows-latest"]'  # Linux, and each leg the history showed a need for
      python-versions: '["3.11","3.13"]'       # the floor first
      core-modules: app app.errors             # import with the package installed and no extras
      extras-modules: app.cli                  # fail to import without its extra
```

| `stack` | Jobs | Inputs it reads |
| --- | --- | --- |
| `go` | `go test` on each `os` and `go-versions` pair: `go build`, `go vet` and `go test -race`. Then `go build` and `go vet` on Linux for each of `targets` | `os`, `go-versions`, `targets` |
| `python` | `pytest` on each `os` and `python-versions` pair, through `uv run --all-extras`. Then the `core-modules` check, and `uv build` with `twine check` | `os`, `python-versions`, `core-modules`, `extras-modules` |
| `bash` | `bats tests/` on each `os`, with bats-support and bats-assert in `~/.local/lib` | `os` |

- **`os` is Linux alone unless the caller names more.** A macOS or Windows leg
  earns its place by code only that platform runs, unmocked, or by a failure
  in its history that only that platform showed. A leg whose tests patch the
  platform runs the same code as Linux.
- **`floor` in `go-versions` is the Go that `go.mod` gives**, its `toolchain`
  line where it has one. Any other entry goes to setup-go as its version, such
  as `stable`, `oldstable` or `1.25`. setup-go fails a leg whose entry it
  cannot resolve.
- **The `core-modules` check installs the package alone at the first of
  `python-versions`.** Each of `core-modules` must import. Each of
  `extras-modules` must exist, and fail to import for want of a module outside
  the package. The suite runs with `--all-extras`, so it cannot catch a core
  module that imports an extra.
- **It runs on GitHub-hosted runners only**, so it takes no `runs-on`. macOS
  and Windows have no self-hosted pool.
- **A `stack` it does not run fails the run**, rather than skipping every job.
- **A check that no input carries stays a job of the caller's own**, beside the
  call: a fuzz target, an install script, a grep for constructs the
  language's floor lacks.

## `image-build.yml` — an image built on the runner's own Docker daemon, its layers cached in the registry

```yaml
  image:
    needs: validate
    uses: datapointchris/reusable-workflows/.github/workflows/image-build.yml@v1
    permissions:
      contents: read
      packages: write                          # the push to ghcr.io
    with:
      image: ghcr.io/<owner>/<name>            # no tag
      tags: |
        type=sha,format=short
      runs-on: '["self-hosted","<label>"]'
      push: ${{ github.ref == 'refs/heads/main' }}
```

| Input | Default | What it does |
| --- | --- | --- |
| `image` | required | The registry path the tags go on. |
| `tags` | required | docker/metadata-action tag rules, one a line. No `latest` is added unless a rule names one. |
| `runs-on` | required | The runner, as JSON. |
| `push` | `false` | Push the image and write the cache. Where false, the build keeps no image unless `upload-image` is set. |
| `upload-image` | `false` | Where `push` is false, upload the image as `image.tar`, an OCI tarball, into the `artifact` output's artifact. |
| `ref` | the run's commit | The branch, tag or commit to check out and build. |
| `context` | `.` | The build context, in the caller's checkout. |
| `context-artifact` | none | An artifact of the caller's run, downloaded into the build context first. It keeps no file modes, so the Dockerfile sets an executable's mode. |
| `file` | the context's `Dockerfile` | The Dockerfile, from the checkout's root. |
| `target` | the last stage | The stage to build. |
| `platforms` | `linux/amd64` | The platforms, separated by commas. |
| `build-args` | none | One `NAME=value` a line. |
| `labels` | the repository's | One `name=value` a line, each replacing the label metadata-action sets. |
| `provenance` | build-push-action's | The provenance attestation, such as `mode=max` or `false`. |
| `sbom` | `false` | Attach an SBOM attestation to the image. |
| `driver` | by runner | `docker` or `docker-container`. Empty takes `docker` on a self-hosted runner and `docker-container` on a GitHub-hosted one. |
| `cache-ref` | `<image>:buildcache` | Where the layer cache lives. |
| `registry` | none | A registry, as `host:port`, that a push logs in to with a password from OpenBao. ghcr.io is always logged in to. A build that does not push reads a cache there only where the registry allows an anonymous pull. |
| `registry-username` | none | The account that pushes to `registry`. |
| `openbao-registry-password` | none | That account's password in OpenBao, as `<path>#<field>`. |
| `openbao-role` | none | The OpenBao role that reads the password and the build secrets. |
| `openbao-build-secrets` | `{}` | JSON from a build secret's id to `<path>#<field>`. Each value reaches the build as a secret file. |
| `github-token-secret` | `false` | Hands the job's `GITHUB_TOKEN` to the build as the secret `github_token`. |

The outputs are `digest`, the image's digest, and `artifact`, the artifact
holding `image.tar` where `upload-image` is true.

- **On a self-hosted runner, the image builds on buildx's `docker` driver.**
  The `docker-container` driver starts BuildKit in a container of its own, and
  sets `Privileged: true` on it, because BuildKit makes a container for every
  `RUN`. A runner pod in a user namespace cannot start one, and fails on
  mounting sysfs. The `docker` driver hands the build to the BuildKit inside
  the runner's Docker daemon, so no second container starts.
- **The `docker` driver exports a cache or a tarball only where the daemon
  stores images in containerd.** `"features": {"containerd-snapshotter":
  true}` in `daemon.json` turns that store on. A fresh Docker 29 install,
  such as a GitHub-hosted runner's, has it on already. The daemon's own
  registry settings then govern the build. A plain-HTTP registry has to be
  listed there, under `insecure-registries` or in a `hosts.toml`.
- **On a GitHub-hosted runner, the image builds on the `docker-container`
  driver**, because the VM is the wall there.
- **Every build reads the cache, and only a push writes it.** A build that
  publishes nothing, such as a pull request's, cannot plant a layer that a
  release then ships. The cache is written with `mode=max`, so a multi-stage
  build caches every stage. A failed cache export leaves the image published
  and the job green.
- **A build that does not push reads the cache with no `registry` login.** It
  reads a ghcr.io `cache-ref` through the job's ghcr.io login. A registry that
  refuses an anonymous pull answers its read with a miss, and the build then
  runs every step and stays green.
- **A build that neither pushes nor sets `upload-image` keeps no image.** It
  checks that the Dockerfile builds. `validate-stacks.yml`'s `image-build` job
  calls it that way for each image its caller lists. Every private repository's artifacts share
  one storage allowance, and past it GitHub refuses every upload on the
  account. So the tarball is uploaded only on request, and no build record is
  uploaded at all.
- **The job declares no permissions, so it holds what the call grants.** A
  call grants `contents: read`, and `packages: write` to push to ghcr.io or
  `packages: read` to pull a private image from it. It adds `id-token: write`
  wherever it reads from OpenBao.

A call with `upload-image: true` and `push: false` hands its image to the
next job, which runs on another runner and cannot see the build job's daemon:

```yaml
  smoke-test:
    needs: image
    runs-on: '["self-hosted","<label>"]'
    steps:
      - uses: actions/download-artifact@v8
        with:
          name: ${{ needs.image.outputs.artifact }}
          path: ${{ runner.temp }}/image
      - run: docker load -i "$RUNNER_TEMP/image/image.tar"   # loads under each tag the call resolved
```

The artifact lasts a day. Its zip stores the layers as they are, because they
are compressed already.

### A password reaches the build as a file, read from OpenBao in the build job

```yaml
    permissions:
      contents: read
      id-token: write                          # the OpenBao login
    with:
      registry: <host:port>
      registry-username: <name>-push
      openbao-registry-password: github/data/<repo>/registry#password
      openbao-role: <repo>
      openbao-build-secrets: '{"profile_password": "github/data/<repo>/profile#password"}'
```

The job logs in to OpenBao once, as `openbao-role`, at `auth/github-actions`,
with the OIDC token GitHub mints for it under the audience `openbao`. OpenBao's
address is `BAO_ADDR` in the runner's environment. `BAO_CACERT` names its CA
where the system trust lacks it. One login reads every value, and the token is
revoked once they are read. The login is `release/with-openbao-login`, read
from this repository at the commit the workflow runs from.

- **Each build secret is written to a file only the runner's user reads**,
  and the build mounts it with `RUN --mount=type=secret,id=<id>`. A step that
  runs whatever happened removes the files.
- **The registry password is written into the job's Docker config**, which
  buildx reads itself. `docker login` would ask the daemon, which refuses a
  plain-HTTP registry it does not list as insecure. The same step removes the
  login.
- **Every value is masked in the log before anything could print it**, a
  line at a time, so a multi-line value such as a key is masked whole. None
  reaches a command's arguments.
- **The role binds this workflow and the caller's own.** In the job's token,
  `job_workflow_ref` names this workflow at the ref the caller pins, such as
  `datapointchris/reusable-workflows/.github/workflows/image-build.yml@refs/tags/v1`.
  `workflow_ref` names the caller's workflow, such as
  `<owner>/<repo>/.github/workflows/release.yml@refs/heads/main`. A role bound
  only to the caller's own workflow files refuses the login. Binding
  `job_workflow_ref` alone lets any workflow that calls this one use the role.
- **On the `docker` driver, the push goes through the runner's daemon.** So
  the daemon lists a plain-HTTP `registry` under `insecure-registries`, or in
  a `hosts.toml`, before the first call. Otherwise it refuses the push, and
  the cache export with it.
- **A runner that allows a privileged container can take
  `driver: docker-container` instead.** That builder reads
  `$BUILDX_CONFIG/buildkitd.default.toml`, where
  `[registry."<host:port>"]` with `http = true` names a plain-HTTP registry.

The registry login runs only where `push` is true. A pull request's call logs
in to OpenBao only where it names build secrets, and a role bound to the
default branch refuses that login. So a pull request's call names none.

## `delete-run-artifact.yml` — an artifact deleted once its last reader is done, rather than kept for its retention

An artifact a run hands from one job to the next is kept for its whole
retention, and a private repository pays for that storage by the hour. A
caller that releases many times a day holds many copies at once. This call
deletes the run's copies once the jobs that read them pass:

```yaml
  delete-release-artifact:
    needs: [build, publish]                    # every job that reads the artifact
    uses: datapointchris/reusable-workflows/.github/workflows/delete-run-artifact.yml@v1
    permissions:
      actions: write                           # deleting an artifact takes it, and nothing else does
    with:
      artifact: ${{ needs.build.outputs.artifact }}
      runs-on: '["self-hosted","<label>"]'     # a pool, as JSON; a GitHub-hosted Ubuntu runner by default
```

- **It deletes every copy under that name, from every attempt of the run.** An
  artifact belongs to the run rather than the attempt, so the run's listing
  holds the copies earlier attempts uploaded. The log names each copy's id,
  size and upload time.
- **A run holding no copy passes with a notice, and `deleted` at 0.** So
  re-running the job finishes a deletion that stopped partway. A copy that
  answers 404 to its delete was gone already, and counts for nothing.
- **`needs:` names every reader.** A failed reader skips the deletion, so
  re-running the failed jobs still downloads the artifact. A reader skipped by
  its own `if` skips the deletion too, unless the deletion's `if` allows for
  it.
- **It is a file of its own because of GitHub's startup check.** GitHub
  refuses a run where any job of a called workflow asks more than its caller
  grants, a job its inputs skip included. The release workflows' callers grant
  `contents: write` alone, so a deletion job inside one would fail all of them.
- **An empty `artifact` fails the job.** An output wired from the wrong job
  arrives empty, and the call would otherwise delete nothing and pass.

## A release retries a GitHub 5xx inside the run before it fails

`go-semantic-release.yml` runs semantic-release up to four times, 15, 30 and
60 seconds apart, because semantic-release retries none of its own calls.
GitHub can refuse the release after an attempt has pushed its tag. The next
attempt then finds that tag and cuts nothing. The workflow creates the tag's
release, as a re-run would. goreleaser retries GitHub's 5xx itself.

`python-semantic-release.yml` retries up to three times, 15, 30 and 60 seconds
apart, once python-semantic-release has made its tag and then failed.
python-semantic-release retries almost no 5xx, and none on a push. It commits
and tags in the checkout before it pushes either, so a failed attempt can
leave both there and nothing on the remote. Each retry pushes the version
commit and the tag itself, then runs python-semantic-release again. That run
finds the tag and cuts nothing, and the workflow creates the tag's release. A
failure before the tag is the project's own, such as its build command, and
fails the run at once.

Both workflows' own reads and writes to GitHub retry a 5xx too. When GitHub
keeps failing past those retries, the run fails. Re-running it then finishes
the release.

## A pinned release asset downloads through the runner's mirror first, for the runner's architecture

github.com's release downloads have answered 504 for hours at a time, which
outlasts any retry. So every step that downloads a pinned tool reads it
through a mirror where the runner names one in `DOWNLOAD_MIRROR`:

```bash
download_release_asset() {
  if [ -n "${DOWNLOAD_MIRROR:-}" ] &&
    curl -fsSL --retry 5 --retry-delay 20 -o "$1" "$DOWNLOAD_MIRROR/${2#https://}"; then
    return
  fi
  curl -fsSL --retry 5 --retry-delay 20 -o "$1" "$2"
}
download_release_asset uv.tar.gz \
  "https://github.com/astral-sh/uv/releases/download/0.12.24/uv-x86_64-unknown-linux-gnu.tar.gz"
```

- **The mirror serves each asset under its github.com path**, as
  `$DOWNLOAD_MIRROR/github.com/<owner>/<repo>/releases/download/<tag>/<file>`.
  A pull-through cache in front of github.com fits that.
- **A runner with no `DOWNLOAD_MIRROR`, as GitHub's hosted runners have,
  reads github.com alone.** So does any download whose mirror fetch fails.
- **The sha256 each step pins checks the download, wherever it came from.**
- **Each step picks its asset by `RUNNER_ARCH`, `X64` or `ARM64`.** It fails
  on any other architecture, naming the tool.
- **Go and Node come from `actions/setup-go` and `actions/setup-node`, which
  read no mirror.** Each installs the version the caller's file names. Each
  falls back to go.dev or nodejs.org when its github.com download fails, so an
  outage there slows the job and does not fail it.

`validate-stacks.yml`'s downloads take the same form, from forge's blocks.
`fixtures.yml`'s `release-downloads` job runs every step that downloads a
github.com release on an `X64` and an `ARM64` runner. It refuses each
github.com release URL and serves the assets from a stand-in mirror. It passes
over a step that runs on macOS alone, as the swift job's XcodeGen install does.
The hosted macOS image names no mirror. Its check reads github.com release URLs
alone. So a download from another host, as the swift setup's swift.org archive
is, goes unchecked there.

## A failed release is finished by re-running it

Each tool pushes the tag before it creates the GitHub release. When creating
the release fails, re-run the failed jobs. The re-run creates the release for
that tag, with notes GitHub generates, and reports it as cut:
`python-semantic-release.yml` sets `released` to `true`, and
`go-semantic-release.yml` sets `version`. The publish job, goreleaser and the
module proxy then run as they would have.

A publish that failed after uploading some of its files is re-run the same
way. `python-publish.yml` uploads only the files the index lacks. Re-running
every job works too: `python-semantic-release.yml` finds the release that the
first attempt cut, and sets `released` to `true` again. So a job gated on
`released` has to be safe to run twice for one version.

goreleaser uploads its binaries after the release exists. Re-running a failed
goreleaser job builds them from the version its earlier semver job reported. A
whole re-run runs semver again, and finds the tag already released. Under
`goreleaser: true`, a release with no assets is unfinished. So semver sets
`version` to its tag's, and goreleaser builds it.

A re-run acts only on a tag at or after the commit the run was started for. An
older release's tag missing its release is left alone.

A re-run can come after a newer release has been cut. The release it creates is
then not marked Latest, and the newer release keeps that mark.

## A run the branch has moved past releases its own commit, unless a workflow changed since

A push landing while a run waits on its gate starts a run of its own. The
caller's workflow-level `concurrency` group holds that run pending until the
older one ends, so two runs never cut a version at once.

Both release workflows tag the run's own commit. GitHub answers 403 to a
`GITHUB_TOKEN` tag at a commit whose workflow files differ from the branch's,
because the token holds no `workflows` permission. It takes one at a commit
whose workflow files match. So the `tip` step compares the run's commit with
the branch on `origin`. Where the files match, the run releases its own commit,
and the newer run resolves from that release. Where a workflow file changed
since, or the commit is off the branch, the run writes a notice and cuts
nothing.

`static-site-release.yml` runs the same check before it pushes anything, so a
run it leaves to a newer push pushes no image either. Its caller's `paths`
filter therefore lists `.github/workflows/**` beside the site's own files. A
push that changes a workflow file then starts the run that releases the commits
before it.

A Python caller that writes its version into a file is the exception, through
`version_toml`, `version_variables` or `assets`. Its release commits that file
on top of the run's commit, and the moved branch refuses the push as
non-fast-forward. So that caller's run always leaves the release to the newer
push.

A run that cuts nothing returns an empty `version` and `released` as `false`,
so goreleaser, the module proxy and a publish job skip. The newer push's run
releases its commits.

A re-run finishing a failed attempt goes on. That attempt's tag sits at the
run's commit, or on the version commit it made directly on top. No newer run
creates that release. Any other release tag past the run's commit belongs to a
newer push, whose release already holds the commit. A re-run that finds one
cuts nothing.

A push landing in the seconds between the check and the tag still fails the
run where it changes a workflow file, or where the release writes a version
commit. When the newer run fails its gate, these commits wait for the next push
that passes it.

## A green run says in its log what it released

A release run passes when it publishes, when no commit calls for a version, and
when it leaves the release to a newer push. The step `Say what the release did`
prints which, as one line of the job's log:

```text
release-outcome: published v1.2.3
release-outcome: nothing to release
release-outcome: left to a newer push
```

The same text goes out as a `::notice::`, so the run's page shows it. A program
reads the plain line, because reading a notice needs `checks: read` and a job's
log needs only `actions: read`:

```bash
gh api repos/<owner>/<repo>/actions/jobs/<job id>/logs | grep -oE 'Z release-outcome: .*'
```

One job of a run prints it, and the step is skipped in every other job:

| Called as | `published <tag>` | `nothing to release` | `left to a newer push` |
| --- | --- | --- | --- |
| `python-semantic-release.yml` | `release` | `release` | `release` |
| `go-semantic-release.yml`, whole | `semver` | `semver` | `semver` |
| the same with `goreleaser: true` | `goreleaser`, once the binaries are up | `semver` | `semver` |
| the same in stages | `semver` under `stage: publish` | `semver` under `stage: version` | `semver` under `stage: publish` |
| `go-release-assets.yml` | `publish`, once every asset is up | the caller's version job | `publish` |
| `static-site-release.yml` | `release`, once the commit is tagged | never, because every commit takes a version | `release` |

A re-run of a commit that is already released names that release again. A run
under `noop` or `dry` prints nothing, and neither does a failed job.

## `webapp-deploy.yml` — a web app's compose file pushed with each image pinned by digest, or its release sent to the deploy webhook again

A web app's host runs its deploy directory: the app's compose file with each
image pinned to a digest, pushed with ORAS as
`<deploy-directory>:sha-<the commit's first 12 characters>`. A deploy receiver
pulls that version once the release run finishes. `mode` picks one of two
jobs.

`mode: deploy` pushes the deploy directory. It runs after the image builds, in
the same run:

```yaml
  deploy-directory:
    name: Push the deploy directory      # what a skipped call is listed as
    needs: [image-api, image-web]
    uses: datapointchris/reusable-workflows/.github/workflows/webapp-deploy.yml@v1
    permissions:
      contents: read
      packages: write                    # pushes to ghcr.io with the job's token
    with:
      mode: deploy
      deploy-directory: ghcr.io/<owner>/<app>/deploy
      images: |                          # <an image line's whole value>=<what pins it>
        <app>-api=ghcr.io/<owner>/<app>-api@${{ needs.image-api.outputs.digest }}
        ghcr.io/<owner>/<app>-web:latest=ghcr.io/<owner>/<app>-web:${{ needs.image-web.outputs.version }}
```

- **Each pin replaces the one image line whose whole value it names.** The
  registry resolves a reference by tag to its digest, so the line names a
  digest either way.
- **A line no pin names stays as written**, such as a database pulled by its
  tag. A line that names neither a tag nor a digest fails the render, because
  the host would pull whatever `:latest` is then.
- **A published version is never replaced.** A re-run that renders the same
  bytes pushes nothing, and other bytes under a published version fail the
  job. Every push is pulled back by its tag and compared byte for byte.
  ghcr.io can answer "not found" for a tag just after its push, so the
  read-back waits up to 30 seconds for the tag.
- **A registry that takes a password from OpenBao** takes `registry`,
  `registry-username`, `openbao-registry-password` and `openbao-role`. Its
  calling job grants `id-token: write` in place of `packages: write`. A
  registry served over plain HTTP also takes `plain-http: true`. The job logs
  in through this repository's `release/with-openbao-login`, read at the
  workflow's commit, at the `BAO_ADDR` in the runner's environment.
- **The OIDC token names this file as its `job_workflow_ref`, and the caller's
  workflow as its `workflow_ref`.** Each caller's job presents the same
  `job_workflow_ref`. So a role that accepts this file binds `workflow_ref` to
  the caller's own workflow files, or any workflow on the branch that calls this
  file logs in as that role. Change the role before the caller switches, or its
  push stops where OpenBao refuses the role.

`mode: redeploy` sends the receiver the newest finished run of the caller's
release workflow at the dispatched commit, as GitHub's `workflow_run.completed`
would. It rebuilds nothing:

```yaml
on:
  workflow_dispatch:

jobs:
  redeploy:
    uses: datapointchris/reusable-workflows/.github/workflows/webapp-deploy.yml@v1
    permissions:
      actions: read                      # reads the release runs and their jobs
    with:
      mode: redeploy
      webhook-url: https://<receiver>/hooks/<app>
      release-workflow: release.yml      # the file whose runs the receiver deploys
    secrets:
      WEBHOOK_SECRET: ${{ secrets.WEBHOOK_SECRET }}
```

- **`X-Hub-Signature-256` is an HMAC-SHA256 of the payload under
  `WEBHOOK_SECRET`.** The key reaches openssl on stdin, never a command line.
- **A release run can succeed without pushing a deploy directory**, where its
  push changed nothing the images read. So redeploy sends the newest run, at or
  before the commit's, in which the deploy job succeeded. A failed run is sent
  as it is.
- **`jobs-the-receiver-also-requires` names any other job the receiver
  requires**, such as a browser test. The walk passes a run where one of them
  did not succeed.

A receiver that reads job names finds the deploy job in one of two forms:

- **Where the calling job runs**, the jobs API lists `<calling job's name> /
  Push the deploy directory`.
- **Where the calling job is skipped**, it lists one job under the calling job's
  name alone, with no called job.

A calling job named `Push the deploy directory`, as above, is listed under
that name when skipped, as a deploy job of the caller's own would be. A gate
that accepts `Push the deploy directory` and any name ending in
`/ Push the deploy directory` then works before and after a caller switches.
Change the gate before the first caller switches. The redeploy walk accepts
both forms. Renaming the deploy job breaks every receiver that reads it.

## `docs-deploy.yml` — a MkDocs site built under a pinned uv, uploaded as `site`, and pushed to gh-pages on request

```yaml
# .github/workflows/deploy-docs.yml
name: Deploy Docs

on:
  push:
    branches: [main]
    paths:                                     # every file the build reads
      - docs/**
      - mkdocs.yml
      - pyproject.toml
      - uv.lock
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: deploy-docs                           # two gh-pages pushes would race to force-push the branch
  cancel-in-progress: false

jobs:
  docs:
    uses: datapointchris/reusable-workflows/.github/workflows/docs-deploy.yml@v1
    permissions:
      contents: write                          # gh-pages pushes; artifact needs only read
    with:
      deploy-target: gh-pages                  # or artifact, which stops at the upload
      python: "3.14"                           # set as UV_PYTHON; 3.13 by default
      build-command: uv run --frozen --only-group docs mkdocs build --strict
      runs-on: '["self-hosted","<label>"]'     # a pool, as JSON
```

The job checks out the caller, installs uv through setup-uv, and runs the build
command in `directory`. It uploads `site-path` as the artifact `site`, kept for
one day. The docs hub pulls it as soon as the run completes.

- **`artifact` stops at the upload.** The docs hub pulls `site` from the
  caller's run, which it finds by the caller's workflow path. So the artifact
  name is fixed, and the caller's file keeps its path.
- **`gh-pages` then runs `uv run --frozen mkdocs gh-deploy --force`, on the
  default branch only.** A pull request's run, or a dispatch from another
  branch, builds and uploads the site and leaves the public copy alone.
- **A run never puts older docs back on `gh-pages`.** gh-deploy names the
  commit it published in the branch's commit message. Where that commit
  descends from the run's own, the step prints a notice and pushes nothing. So
  re-running a failed job is safe after a newer run published. The caller's
  concurrency group keeps two pushes from running at once.
- **Any other `deploy-target` fails the run before checkout.** The input is a
  string so that a later release can add a target without retyping it.
- **Nothing is synced before the build command.** Its own `uv run` flags decide
  what is installed. The default `--frozen` installs `uv.lock`'s default
  groups. `--only-group docs` installs that group alone, and `--with mkdocs`
  adds a tool outside the lock. The gh-pages push builds again under
  `uv run --frozen`, so it needs mkdocs among the default groups.
- **uv downloads the Python that `python` names where the runner has none.**
  So a self-hosted runner needs no Python.

A site served from an image of its own calls `static-site-release.yml`
instead.

## `static-site-release.yml` — a static site in its own Caddy image, versioned by its commits, and released as signed manifests Flux applies

```yaml
# .github/workflows/release.yml
name: Release

on:
  push:
    branches: [main]
    paths:                                     # every file the build reads, and every workflow file
      - docs/**
      - mkdocs.yml
      - pyproject.toml
      - uv.lock
      - .github/workflows/**
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: release-site                          # one release at a time
  cancel-in-progress: false

jobs:
  site:
    uses: datapointchris/reusable-workflows/.github/workflows/static-site-release.yml@v1
    permissions:
      contents: write                          # the commit's tag
      id-token: write                          # the keyless signature
      packages: write                          # pushes to ghcr.io with the job's token
    with:
      registry-path: ghcr.io/<owner>/<repo>    # the image goes to .../web, the manifests to .../manifests
      run-as-user: 10001                       # the image's USER and the pod's runAsUser
      prefix: /<repo>/                         # served beside other sites on one host
      tag-prefix: site/                        # where the repository's v tags are another release's
```

The job builds the site as `docs-deploy.yml` does, indexes it, builds the
image, pushes the manifests, signs them, and tags the commit
`<tag-prefix>v<version>`.

- **The version is `1.<first-parent commits on the release branch>.0`.** A
  later commit always takes a higher version, so a change to content alone
  still releases. A run on any other ref fails before it builds, because its
  count would claim a version the branch has not reached. `release-branch`
  names the branch where it is not the default.
- **Rewriting the release branch breaks the version order.** A commit that
  counts to a version another commit took fails, because a published version
  is never replaced. One that counts below the newest version publishes, and a
  Flux source following the newest never applies it.
- **Pagefind indexes the built site alone**, into `<site-path>/pagefind/`.
  Served under `prefix`, the bundle sits at `<prefix>pagefind/`. Pagefind takes
  a merged bundle's result URLs from the path before `pagefind/`. So a hub that
  merges it with `mergeIndex: [{bundlePath: "<prefix>pagefind/"}]` links each
  result under the prefix, and nothing strips the prefix in front of the site.
- **The image is the pinned Caddy image with one layer added**: the site under
  `/srv/site<prefix>` and `/etc/caddy/Caddyfile`. crane appends the layer, so
  the runner needs no Docker daemon. The build runs with `SOURCE_DATE_EPOCH`
  at the commit's time, and the layer's files carry that time and no owner.
  So a MkDocs site builds the same digest from the same commit on any day.
- **Caddy serves on port 8080 and answers `/health`.** Hashed `.min.js` and
  `.min.css` bundles keep for a year, and every other path is revalidated on
  each load. A path with no file gets `<prefix>404.html` where the site has
  one. Each response carries `content-security-policy`, whose default suits a
  Material for MkDocs site with Pagefind.
- **The manifests are a Deployment and a Service named `name`**, which takes
  the repository's name where it is empty. The pod runs the image by digest as
  `run-as-user`, on a read-only root with `/data` and `/config` as emptyDirs,
  and pulls with `image-pull-secret` where one is named. The caller's Flux
  Kustomization sets the namespace, and may patch either object.
- **The manifests are pushed as `unsigned-<version>`, signed by digest, and
  only then tagged `<version>`.** A Flux source following a semver range never
  sees a version before its signature exists.
- **`signing-key` signs with an OpenBao transit key**, and writes no entry to
  Sigstore's public log. The run's summary prints the key's public half, which
  the Flux source verifies against. With no key, cosign signs keylessly. The
  certificate then names this file at the ref the caller pinned, as
  `https://github.com/datapointchris/reusable-workflows/.github/workflows/static-site-release.yml@refs/tags/v1`.
  Its repository extension names the caller.
- **A keyless certificate from this file says nothing about the caller's
  branch.** When a run on another branch of the caller passes that branch as
  `release-branch`, the run earns the same certificate. So a Flux source never
  trusts this file's identity alone. The caller adds a job after this one, in
  its own workflow file, with `id-token: write`. That job signs the `manifests`
  output with `cosign sign --yes`. Its certificate names the caller's file and
  ref, as
  `https://github.com/<owner>/<repo>/.github/workflows/<file>@refs/heads/main`.
  No run on another branch can earn that identity. The Flux source matches it
  in `matchOIDCIdentity`, and keeps its last verified release until that job
  ends.
- **A re-run pushes nothing that an earlier attempt pushed.** It first reads
  `manifests:<version>` and `manifests:unsigned-<version>`. Where the version
  is tagged, it only tags the commit. Where only the unsigned tag is there, it
  signs and tags that digest, and keeps a signature that already verifies. So
  a registry that grants only `create` on the manifests accepts a re-run on
  any later day. A tag whose revision names another commit stops the run.
- **A registry that takes a password from OpenBao** takes `registry`,
  `registry-username`, `openbao-registry-password`, `openbao-role` and
  `plain-http`, as `webapp-deploy.yml`'s inputs of the same names do. Its
  calling job grants `id-token: write` in place of `packages: write`. Its role
  binds this file's `job_workflow_ref`, as that section says.

## Callers pin `@v1`, and a change reaches them only through a release

```bash
gh release view -R datapointchris/reusable-workflows   # the release v1 points at, and its notes
```

`v1` moves to every 1.x.y release. A change that would break a caller is
released as 2.0.0 and moves `v2`, and `v1` stays where it was. A re-run that
finishes an older release's failed attempt never moves `v1` back onto it.

Every push runs both release workflows, and each stack of `cross-platform.yml`,
against the projects under `tests/fixtures`: on a branch before it merges, and
on `main` before a version is cut. The Python workflow computes a release without writing one. The Go
workflow builds a goreleaser snapshot. On a branch, both finish steps also
create a release on GitHub itself, on scratch tags the run deletes.
`python-publish.yml`'s build and upload steps run in the bats suite, against a
local pypiserver that already holds part of the release. `validate-stacks.yml`
runs against `tests/fixtures/validate-stacks`, one project for each stack with
a job, and for swift an app and a package. Every one of its jobs runs on `main`
as on a branch. `delete-run-artifact.yml` deletes what the staged build kept,
once its last reader passes, then runs again with nothing left. A job after both reads the
run's whole artifact listing, and fails where a copy is still there.
On a branch, `go-release-assets.yml` builds `tests/fixtures/go` for two
targets and publishes it on a scratch tag, which a job after it deletes. That
job first downloads each asset, checks it against `checksums.txt`, and runs
the Linux binary, which prints the tag's version. `delete-run-artifact.yml`
then deletes the call's artifact, and a job fails where a copy remains.

`docs-deploy.yml` builds the site under `tests/fixtures/docs`, and a job after it
checks that the `site` artifact holds the page's `index.html`.
`webapp-deploy.yml` pushes a fixture's deploy directory to ghcr.io twice, and
its redeploy steps run in the bats suite against a stub of the Actions API and
the webhook.

`image-build.yml` builds an image twice on each buildx driver, on GitHub-hosted
runners. The first call pushes it and its cache to ghcr.io. The second, on a
fresh runner, reads that cache without a secret that every `RUN` needs, so it
passes only where each step came from the cache. A third call names `ref` and
takes `suffix.txt` from a `context-artifact`. A following job loads each
artifact and runs each image. The bats suite runs the step that
reads OpenBao through the login script, against a stand-in.

The tools inside are pinned too: semantic-release and its plugins, goreleaser,
uv, twine, ORAS, bats and its two helpers, python-semantic-release by its
version on PyPI, and the BuildKit image the `docker-container` driver starts.
semantic-release
and each of its plugins are downloaded from their GitHub releases and checked
against a sha256 in the workflow. So semantic-release never asks its plugin
registry for a plugin. That registry serves both the plugin and its checksum.
A version of any of them moves only in a commit here, and reaches callers only
through a release.
