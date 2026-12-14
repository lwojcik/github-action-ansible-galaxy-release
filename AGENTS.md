# Working in this repository

A composite GitHub Action that releases Ansible roles and collections to GitHub and Ansible Galaxy. [README.md](README.md) describes how to use it.

Inputs, outputs, the version rules in `cliff.toml` and what a release writes to the caller's repository are the public interface. Treat renaming or removing any of them as a breaking change.

`release.sh` runs in the caller's repository and must stay safe to run again after a failure. `scripts/release-action.sh` releases this repository.

## Checks

The commands are under Development in the README. Add a case to `tests/` for every change in behaviour.

Releases go through the Release workflow. Do not tag or edit `CHANGELOG.md` by hand.
