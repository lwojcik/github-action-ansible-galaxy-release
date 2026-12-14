# Ansible Galaxy Release

[![Tests](https://github.com/lwojcik/github-action-ansible-galaxy-release/actions/workflows/tests.yml/badge.svg)](https://github.com/lwojcik/github-action-ansible-galaxy-release/actions/workflows/tests.yml)

A GitHub Action that releases an Ansible role or collection. It works out the next semantic version from [Conventional Commits](https://www.conventionalcommits.org), writes the changelog, tags, creates a GitHub release (optional) and publishes to [Ansible Galaxy](https://galaxy.ansible.com).

## Usage

```yaml
name: Release
on: workflow_dispatch
permissions:
  contents: write
  statuses: read
concurrency:
  group: release
jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0

      - name: Release to Ansible Galaxy
        uses: lwojcik/github-action-ansible-galaxy-release@v1
        with:
          galaxy-api-key: ${{ secrets.GALAXY_API_KEY }}
```

Check the repository out first, with `fetch-depth: 0`. A repository with a `galaxy.yml` is released as a collection, any other as a role.

If the release branch is protected, give `actions/checkout` a `token` that may push to it.

To require CI to have passed, and to check a collection before anything is pushed:

```yaml
        with:
          galaxy-api-key: ${{ secrets.GALAXY_API_KEY }}
          required-statuses: |
            ci/circleci: check
            ci/circleci: molecule
          requirements: requirements-test.txt
          check-command: tests/galaxy_import.sh
```

Commit statuses need the `statuses: read` permission. Check runs, such as GitHub Actions jobs, need `checks: read` in a private repository.

## Inputs

| Input | Default | Meaning |
|---|---|---|
| `galaxy-api-key` | | Ansible Galaxy API token. Required unless `dry-run` is on. |
| `required-statuses` | | Commit statuses or check runs that must have passed on the released commit, one per line. |
| `branch` | `main` | The only branch to release from. |
| `check-command` | | Command to run after the version is written and before anything is pushed. It doesn't get the Galaxy token. |
| `requirements` | | Pip requirements files that `check-command` needs, separated by spaces. Their pins win over the action's. |
| `python-version` | `3.14` | Python to run the release tools with. |
| `github-release` | `true` | Create a GitHub release. When `false`, the version is still tagged, pushed and published to Galaxy. |
| `dry-run` | `false` | Only print the next version and its changelog entry. |

## Outputs

| Output | Meaning |
|---|---|
| `version` | The released version, or the next one in a dry run. |
| `released` | Whether this run released that version. |

## Versions

Tags are `vX.Y.Z`, and the first release is `0.1.0`. A `feat` commit bumps the minor version; `fix`, `perf`, `refactor`, `revert` and `docs` bump the patch. A breaking change bumps the major version, or the minor one before `1.0.0`. `style`, `test`, `build`, `ci` and `chore` commits don't cause a release.

To change these rules, add your own [`cliff.toml`](https://git-cliff.org/docs/configuration) to the repository. It replaces [the built-in one](cliff.toml).

## What a release changes

- Adds an entry to `CHANGELOG.md`.
- Sets `version` in a collection's `galaxy.yml`.
- Updates lines in `README.md` of the form `    version: X` (four spaces) that name the previous version, `vX.Y.Z` for a role and `X.Y.Z` for a collection. The first release updates every such line.
- Commits these as `chore: release X.Y.Z`, tags the commit and pushes both at once.

If a run fails after the push, run it again: it finishes only the missing steps.

## Development

```sh
pip install -r requirements-test.txt
shellcheck --shell=sh release.sh scripts/*.sh tests/*.sh .githooks/commit-msg
actionlint
tests/release_test.sh && tests/release_action_test.sh
```

In CI, `tests/fixture.sh` also has the action release a small fixture collection on every push, with GitHub and Galaxy faked.

Commit messages follow Conventional Commits (`git config core.hooksPath .githooks`). The Release workflow releases the action and moves the `v1` tag.

## License

[MIT](LICENSE)
