# Contributing

← [Documentation index](README.md)

## Workflow

Contributions go through a **fork** and a **pull request (PR)**. You can't push directly to the original repository; the maintainer reviews the PR and merges it.

### 1. Fork and clone

Click **Fork** on [github.com/sergeydi/MCP-Notes](https://github.com/sergeydi/MCP-Notes). That creates a copy under your account.

```bash
git clone https://github.com/<your-user>/MCP-Notes.git
```
Downloads your fork. `origin` now points to your fork; that's where you push.

```bash
git remote add upstream https://github.com/sergeydi/MCP-Notes.git
```
Adds the original repository as a second remote called `upstream`, so you can fetch the maintainer's latest changes.

### 2. Create a branch

```bash
git switch -c feature/<issue-number>-<short-description>
```
Creates a new branch and switches to it. Work on a branch, never on `main`, so `main` stays a clean copy of upstream.

### 3. Commit and push

```bash
git add <files>
```
Marks the changed files for the next commit. List files explicitly instead of `git add .`, so local signing changes or private notes aren't included by accident.

```bash
git commit -m "Short description of the change"
```
Saves the staged changes as a commit on your branch.

```bash
git push -u origin feature/<issue-number>-<short-description>
```
Uploads the branch to your fork. `-u` links the local branch to the remote one, so later you only need `git push`.

### 4. Open a pull request

On GitHub, your fork shows a **Compare & pull request** button. Open the PR against `sergeydi/MCP-Notes:main`.
- Open it as a **draft** early, so the maintainer sees the direction before everything is done.
- Write `Closes #<issue-number>` in the description to link the issue. It closes automatically when the PR is merged.

### 5. Stay up to date

```bash
git fetch upstream
```
Downloads the latest changes from the original repository without changing your files.

```bash
git rebase upstream/main
```
Replays your commits on top of the newest `main`. If there are conflicts, Git stops and shows the files; fix them, run `git add <file>`, then `git rebase --continue`.

```bash
git push --force-with-lease
```
Updates your PR branch after a rebase. A rebase rewrites history, so a normal push is refused. `--force-with-lease` only overwrites if nobody else pushed to the branch meanwhile.

## Before you open a PR

- [ ] For larger features, the approach is agreed in the issue first.
- [ ] The macOS **and** iOS builds succeed (see [Getting Started](getting-started.md#build-and-run)).
- [ ] Tests pass, and new logic has tests (see [Testing](testing.md)).
- [ ] No local signing or team changes in `project.pbxproj`.
- [ ] `CLAUDE.md` and these docs are updated if the architecture changed.
- [ ] The PR is small and focused; split big features into several PRs.

## Code conventions

- MVVM: Views → ViewModels → Services, never the other way round.
- Types are `@MainActor` by default. Blocking work goes in an actor or `Task.detached`.
- No force-unwrap (`!`) outside tests.
- All note file access goes through `FileService` / `FileServicing`.
- Platform-only code: filter the file in `project.pbxproj`, or use `#if os(...)` for small differences (see [Platforms](platforms.md)).
- Write tests with Swift Testing, one `@Suite` per component.
