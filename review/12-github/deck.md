# GitHub

## Signing in {#sign-in}

@code bridge/github.cljs::taxonomy-repo

The taxonomy repository is where main opens from, and where pull requests are listed from and opened against.
It is set at build time, and defaults to a fork while saving is tested.

@code bridge/github.cljs::sign-in!

For now a person pastes a personal access token; sign-in through the token-exchange function comes later.
The bridge checks it by asking GitHub whose it is, and keeps it, with the login and name.
Elm has it only while it is typed into the sign-in form, and drops it with the form; no answer from the bridge carries it.

@code bridge/github.cljs::keep!

The session is kept in the tab's sessionStorage too (design doc, Decisions: Sign-in), so a reload stays signed in and closing the tab signs out.
Any script on the page could read it there, which is why the README asks for a narrow token.

@code bridge/github.cljs::user

At start the bridge gives Elm who is signed in, as the `gitHub` flag (`bridge/main.cljs`), and `init` reads it.

@code bridge/github.cljs::request

Every call goes straight to api.github.com, which accepts any origin.
A failure says what to do about it: a refused token, a missing file, a rate limit.

@code src/Update/Dialog.elm::update.OpenSave

Save asks to sign in first, then goes on to the save form; so do opening, reviewing and merging a pull request.

## Opening a branch {#open}

@code src/Route.elm::gitHubSource

`/gh/{owner}/{repo}/tree/{ref}` names a branch, tag or commit, and `/gh/{owner}/{repo}/pull/{n}` a pull request.
A ref can hold slashes, so it is the rest of the path, read by hand.

@code bridge/github.cljs::open-text

The ref is resolved to its commit first, and the file read at that commit, so a save builds on exactly what was opened.
A branch answers with its commit; a tag or commit is asked for by name.
The workspace learns whether it is on a branch, which a save can commit to, unless that is the taxonomy repository's default branch, which changes only through pull requests.

@code bridge/github.cljs::read-at

The YAML is read if the commit has it, else the JSON it was converted from.

@code bridge/source.cljs::read-source

The workspace keeps the repository and commit it came from, and the branch it is on.

@code src/View/GitHub.elm::sourceFormView

The start screen opens from GitHub through three fields, owner, repository and ref, filled at first with the taxonomy repository and main.

@code src/GitHub.elm::sourceSuggestions

Each field has a dropdown: owners are the taxonomy repository's, the person signed in and the owners of its forks; repositories the taxonomy repository or the owner's fork; refs the repository's branches, its default first, then tags.
Typing narrows the list.
Choosing an owner fills in their fork and its default branch.

@code bridge/github.cljs::forks

The forks are asked for once, a hundred to a call, and a repository's branches and tags once each, so typing costs no calls: without a token GitHub allows sixty an hour.

@code src/GitHub.elm::gitHubLink

A link to a branch pasted into any field fills all three; a link to a pull request opens it.

@code src/GitHub.elm::gitHubTitle

The tab is titled with the branch, or owner:branch for a fork.

## Saving to a branch {#save}

@code bridge/github.cljs::commit-onto!

Saving commits and opens no pull request.
A workspace on a branch commits onto it, or onto a new branch if the person chooses; any other workspace onto a new branch.
Committing onto a branch moves it only forward, so a branch someone else pushed to since is refused, not overwritten.

@code bridge/github.cljs::new-branch-start

Someone with write access makes a new branch in the taxonomy repository; anyone else in their fork.
It starts at the commit the workspace was opened from, when that is in one of the two.
The bundled file, a file from disk and a branch of someone else's fork have no such commit, so theirs starts at main as it is now.

@code bridge/github.cljs::commit-file

The export is committed as Master-OB-OpenAPI.yaml, beside any JSON, through the Git Data API: a blob, a tree on the parent's tree, and a commit.

@code bridge/github.cljs::fork-of

A fork is made if there is none.
GitHub makes it in the background, so the editor waits until it answers.

@code src/Requests.elm::stamp

The branch name defaults to the time, so it is unlikely to be taken; a taken one is refused.

@code src/Dialogs.elm::commitsOnto

On a pull request, only the person who opened it commits onto its branch; a reviewer's edits go to a branch of their own.
The bridge refuses it too.

@code bridge/workspace.cljs::saved-onto!

After a save the commit is the workspace's saved state: nothing is left to save but edits made while it ran, and the next save builds on it.
A pull request saved to a new branch becomes that branch's workspace, its changes counted from the commit.

@code src/Requests.elm::moveWorkspace

A workspace is known by its source, so a save to a new branch moves it there: its tab, its URL and its name in the bridge.

## Saving on a newer main {#replay}

A new branch from the current main must not undo what was merged since the workspace's file was made.

@code bridge/saving.cljs::start-text

What the workspace changed is measured from where it started: the bundled file as built in, or the commit where a fork's branch left main.
A branch with nothing in common with main is refused.

@code core/src/taxonomy/replay.cljs::replay!

Those changes are made again on main as it is now.

@code core/src/taxonomy/replay.cljs::clash?

Where both sides changed the same thing, or one deletes what the other uses, nothing is saved and the dialog names the changes that clash.
So neither side's work is overwritten unseen.

@code bridge/saving.cljs::save-new!

Once the commit is made, the workspace takes in what main brought, so it shows what was saved.

@code bridge/saving.cljs::on-main

A file from disk has no known past, so it is saved whole, and the form says so.

## Pull requests {#pulls}

@code bridge/saving.cljs::open-pull!

Open a pull request, offered after a save and on a branch with nothing to save, asks only for a title.
The description is the change log since the branch left the taxonomy repository's default branch.
The workspace then becomes the pull request's.

@code bridge/github.cljs::open-pull

A pull request opens at its head commit.
Its changes are measured from the merge base, where its branch left the base, as GitHub's own diff is, so the Changes view shows the whole pull request.
A base with no taxonomy the editor reads leaves them measured from the head.

@code bridge/changes.cljs::changes

So a pull request's workspace has two counts: its changes since the base, and what is not yet saved, which Save and the warning on closing go by.

@code src/View/GitHub.elm::pullBar

The bar shows the pull request's state and whether it can be merged.
Approve and Request changes send a review; they are not offered on one's own pull request.
Merge shows only to someone who can push, when GitHub says it can be merged.

@code bridge/github.cljs::review!

A review names the commit the workspace shows, so it does not count for commits the reviewer has not seen.

@code bridge/github.cljs::merge!

Merge names the head commit the workspace shows, so a branch that moved on is not merged unseen.
GitHub enforces branch protection, required reviews and checks, and its reason is shown when it refuses.

@code src/View/GitHub.elm::pullsView

The start screen lists the taxonomy repository's open pull requests; a click opens one.

# Tests

## A fake GitHub {#tests}

@code e2e/github.spec.mjs::gitHub

The browser tests answer for api.github.com in the page and record what the editor sent, so they never call GitHub.
Commits remember the file they hold, so a pull request opens from what was saved: opening main from its JSON, a refused token, a taken branch, saving to a new branch and onto one, a branch that moved on, opening, merging and reviewing pull requests, a reviewer's edits going to a new branch, saving through a fork, signing out, and a branch still in the format from before the YAML conversion.

@code e2e/replay.spec.mjs

Saving when main has moved on: the bundled file, a fork's branch, a clash, and a file from disk.

@code core/test/taxonomy/replay_test.cljs

The core's tests of replaying changes on a newer base.
