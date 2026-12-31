# AGENTS.md

## No pull requests

This repository does not accept GitHub pull requests; the owner has turned them off. Do not open one.

## How changes land

1. Make the change on a local branch.
2. Get it reviewed.
3. Merge it into `main` with `git merge --ff-only <branch>` (fast-forward only, no merge commits).

CI (`.github/workflows/ci.yml`) runs on pushes to `main`.

## Tests

See the [Test](README.md#test) section of the README.
