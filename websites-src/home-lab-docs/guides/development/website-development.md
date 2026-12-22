# Develop and build the Home Lab site

This document explains how the Home Lab site is published and how to build it
locally, for a preview or as the check that precedes a commit.

## Publication

The documentation workflow (`.github/workflows/documentation.yaml`) builds the
site on the pull requests and the pushes to `master` that change the paths its
triggers list. A push to `master`, or a manual run of the workflow on `master`,
also deploys the build to GitHub Pages as an artifact. The built site is not
committed: `docs/` is the gitignored output directory of a local build.

- The Pages source of the repository is GitHub Actions:
  `gh api repos/{owner}/{repo}/pages` shows `build_type: workflow`.
- The `github-pages` environment, which the deployment job targets, accepts
  deployments from `master` only.
- The repository sets no custom domain: the site is served under the custom
  domain of the account's user site, as GitHub's documentation describes for
  [project sites](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/about-custom-domains-and-github-pages).
- A build that fails on `master` deploys nothing, and the site keeps its last
  deployment: the failed workflow run is the only signal.

## Build the site locally

1. Run the build script:

    ```shell
    scripts/run-mkdocs.sh serve home-lab-docs ./websites-src/home-lab-docs ./docs
    ```

## Documentation change workflow

After editing any file under `websites-src/`, run this pipeline before
committing:

1. Format the changed files:

    ```shell
    scripts/format.sh <changed file> [...]
    ```

2. Build the site:

    ```shell
    scripts/run-mkdocs.sh build home-lab-docs ./websites-src/home-lab-docs ./docs
    ```

    The build is strict: a broken link or anchor fails it here as it would in
    the workflow, where a failure on `master` leaves the change unpublished.

3. Run the authoritative check-mode lint, capturing the full output to a log
   file:

    ```shell
    scripts/lint.sh > lint.log 2>&1
    ```

    Review `super-linter-output/super-linter-summary.md` for the per-linter
    verdict.

4. Commit the sources. The proposal states the word change that
   `test/scripts/docs-shape-test.sh word-count` prints for its files, and any
   raised ceiling.

New pages don't need navigation configuration: MkDocs generates the navigation
from the directory tree.

## Build the site from committed sources only

The build reads the working tree, including uncommitted changes and untracked
files, so a failure can come from the page of another session. To check the
sources of one commit alone, build them in a temporary worktree. A copy of the
files is not enough because the build script needs a Git repository.

1. Create the worktree outside the repository:

    ```shell
    git worktree add --detach <worktree directory> <commit>
    ```

2. Build the site from the worktree directory:

    ```shell
    scripts/run-mkdocs.sh build home-lab-docs ./websites-src/home-lab-docs ./docs
    ```

    The lint script runs from the worktree as well, so the check-mode lint run
    can cover the same sources as the build; the
    [operational scripts guide](./operational-scripts.md) describes how it
    mounts the main repository's metadata.

3. Remove the worktree; the lint script hands its outputs back to the host user,
   so they do not block the removal:

    ```shell
    git worktree remove --force <worktree directory>
    ```

    A build that failed does block it: the build script stops before it restores
    the ownership of the files, and `docs/` stays root-owned. Delete that
    directory, and nothing else, through a container first:

    ```shell
    docker run --rm --volume <worktree directory>:/wt alpine:3 rm -rf /wt/docs
    ```
