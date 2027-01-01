# GitHub

## The taxonomy repository {#taxonomy-repo}

@code bridge/github.cljs::taxonomy-repo

The taxonomy repository is where main opens from, and where pull requests are listed from and opened against.
It is set at build time, and defaults to a fork while saving is tested.

## Signing in {#sign-in}

A person signs in on GitHub's own page, in a popup, so what is open in the editor stays open.
GitHub gives the popup a code, and a small function of ours trades the code for a token, since that takes a secret no web page can hold.

@code src/View/Dialog.elm::signInBody

The dialog says what the editor will be able to do.
A build with no OAuth app, as in development, says it cannot sign in.

@code src/Update/Dialog.elm::update.OpenSave

Save asks to sign in first, then goes on to the save form; so do opening, reviewing and merging a pull request.

@code bridge/oauth.cljs::ask-code!

The popup opens before anything is waited for, as a browser allows one only in answer to a click.
`state` tells this sign-in's code from any other, and `verifier` shows the function's caller is the browser that asked (PKCE).
GitHub's pages cut the popup off from the editor's tab, so the editor cannot see that it was closed; the button stays, to open it again.

@code bridge/oauth.cljs::finish-popup!

GitHub sends the popup back to `/auth/callback`, a page of the editor's own.
There `bridge/main.cljs` starts no app: the popup hands the code to the other tabs over a BroadcastChannel, and closes.

@code bridge/session.cljs::sign-in!

With the token, the bridge asks GitHub whose it is.
Elm is told the login and name, and never the token.

## The function that holds the secret {#exchange}

@code auth/exchange.cljs::handle

The function answers three paths, and only the editor's own pages: the browser says where a request comes from in `Sec-Fetch-Site`, which no script can set.
It stores nothing, and logs only error codes and names.

@code auth/exchange.cljs::token

A code and its verifier become two tokens.
The access token goes to the page and works for 8 hours.

@code auth/exchange.cljs::cookie

The refresh token, which gets new access tokens, goes only into a cookie that no script can read.
The cookie has no end date, so it goes when the browser closes.

@code auth/exchange.cljs::refresh

The cookie is traded for a new access token and a new cookie.
Only when GitHub refuses the refresh token itself is the sign-in over; after any other failure it may still work, so the cookie is kept.

## One sign-in for all tabs {#session}

A renewal ends the token before it, in every tab.
So the tabs share one sign-in, and only one of them renews it at a time.

@code bridge/signin.cljs::ns

For this sign-in a tab is in one of three states: `out`, `in`, or `joining`, when the browser has a sign-in and the tab does not have it yet.

@code bridge/signin.cljs::step

`step` takes a state and something that happened, and gives the next state and what to do about it.
It does nothing itself and waits for nothing, so an answer that comes late meets the state as it is then.
A renewed token signs in a tab that is joining, and never one that is out: the renewal may have begun before the signing out.

@code bridge/session.cljs::happened!

`happened!` is the only code that changes the session.
It keeps the new one in the tab's sessionStorage, so a reload stays signed in, then does what `step` said.
Any script on the page could read it there, which is one reason the site runs only its own scripts (deck 13).

@code bridge/signin.cljs::initial

Each sign-in has an ID, kept in localStorage.
A tab that was away while another signed out, or changed accounts, finds that its session has another ID, and drops it.

@code bridge/session.cljs::start!

The tab then joins the browser's sign-in, from another tab or from the cookie.
Without an ID in localStorage no one has signed in, so a visitor who never did makes no call.

@code bridge/session.cljs::renew!

A lock (`oauth/alone`) lets one tab renew at a time.
A tab that waited for its turn finds that it has a newer token, or has signed out, and does nothing (`awaits?`).

@code bridge/session.cljs::renewed

Another tab's newer token is taken if there is one; only then is the function asked.

@code bridge/session.cljs::heard

The other tabs' messages go through `step` too: a tab gives its token to one that wants it, takes a newer one, and signs out with them.

@code src/Answers.elm::userChanged

Elm hears of a change on a port of its own, `userChanged`.

## One account while sending {#account}

A save is several calls to GitHub.
If the account changed between two of them, the save would be partly one person's and partly another's.

@code bridge/oauth.cljs::keeping-account..changing-account

A second lock prevents it, across all tabs.
Any number of sends can hold it at once; signing in and signing out need it alone, so they wait until nothing is being sent.
It is not the lock for renewals, since a save may have to renew its token on the way.

@code bridge/session.cljs::as-one

Saves, new pull requests, reviews and merges run inside `as-one`, which holds that lock.
Before and after, it looks whether the sign-in's ID is still the browser's, and if not the tab is signed out (`over?!`).

@code bridge/session.cljs::sign-out!

Signing out removes the sign-in's ID at once, so a page loaded from then on is signed out, even if this tab is closed right after the click.
Once it has the lock it forgets the token in every tab, and the cookie.
Until then the top bar says that it is waiting.

## Calling GitHub {#calls}

@code bridge/session.cljs::request

Every call goes straight from the browser to api.github.com, which accepts any origin.
A token about to expire is renewed first; one that GitHub refuses is renewed, and the call made once more.
If it cannot be renewed yet, a token that still works is used.

@code bridge/api.cljs::call

The browser may not answer from its cache without asking GitHub, as a pull request may have been merged since.

@code bridge/api.cljs::answer

A call fails after two minutes without an answer, so that signing out never waits for good.

@code bridge/api.cljs::message-of

A failure is said in words a person can act on: a sign-in that ended, a rate limit, or an organization that has yet to approve the editor.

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
After a failure, entering the field asks again.

@code src/GitHub.elm::gitHubLink

A link to a branch pasted into any field fills all three; a link to a pull request opens it.
What follows a `?` or `#` in it is left out, and escaped characters are read.

@code src/GitHub.elm::gitHubTitle

The tab is titled with the branch, or owner:branch for a fork.

## Saving to a branch {#save}

@code bridge/workspace.cljs::saving!

The workspace cannot be edited while it is being saved, so what is saved is what the person sees.
Other tabs can be.

@code src/Update/Dialog.elm::sendDialog

One thing at a time is sent to GitHub from a workspace: a save, a new pull request, a review or a merge.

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

After a save the commit is the workspace's saved state: nothing is left to save, and the next save builds on it.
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
It is as it was when the save began, so what main brought always fits, and Undo leaves that alone.

@code bridge/saving.cljs::on-main

A file from disk has no known past, so it is saved whole, and the form says so.

## Pull requests {#pulls}

@code bridge/saving.cljs::open-pull!

Open a pull request, offered after a save and on a branch with nothing to save, asks only for a title.
The description is the change log since the branch left the taxonomy repository's default branch, of what is saved: later edits are not in the pull request.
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

@code src/Answers.elm::nowPull

A review, a merge or a new pull request answers with the pull request as it is then.
An older question about it may still be waiting for its answer, which is then dropped.

@code bridge/github.cljs::review!

A review names the commit the workspace shows, so it does not count for commits the reviewer has not seen.

@code bridge/github.cljs::merge!

Merge names the head commit the workspace shows, so a branch that moved on is not merged unseen.
GitHub enforces branch protection, required reviews and checks, and its reason is shown when it refuses.

@code src/View/GitHub.elm::pullsView

The start screen lists the taxonomy repository's open pull requests; a click opens one.
After a failure they are asked for again, on coming back to the start screen or signing in.

# Tests

## A fake GitHub {#tests}

@code e2e/github.spec.mjs::gitHub

The browser tests answer for api.github.com in the page and record what the editor sent, so they never call GitHub.
Commits remember the file they hold, so a pull request opens from what was saved: opening main from its JSON, a taken branch, a save GitHub does not allow, saving to a new branch and onto one, a branch that moved on, opening, merging and reviewing pull requests, a reviewer's edits going to a new branch, saving through a fork, signing out, and a branch still in the format from before the YAML conversion.

@code e2e/fake-sign-in.mjs::fakeSignIn

These tests sign in through a fake too: the popup comes straight back with a code, and a made-up token is given for it.

@code e2e/replay.spec.mjs

Saving when main has moved on: the bundled file, a fork's branch, a clash, and a file from disk.

@code core/test/taxonomy/replay_test.cljs

The core's tests of replaying changes on a newer base.

@code e2e/tab-state.spec.mjs::test.a-file-can-be-read-and-not-*

With GitHub's answer to a save held back: the file can be read and not edited, and signing out waits, in the same tab or another.

## Signing in, tested {#sign-in-tests}

@code tests/signin.test.mjs

`step` on its own, and up to three tabs with random renewals, messages and signings out in any order: after signing out, every tab is signed out.

@code e2e/sign-in.spec.mjs

Signing in itself, with several tabs: a popup cancelled, or closed and opened again, a callback nobody asked for, one renewal for all tabs, a new tab joining, and signing out everywhere, also in the middle of a renewal, while a tab is joining, or while one is away.

@code tests/exchange.test.mjs

The function in Node, with a fake GitHub: what goes to the page and what into the cookie, who is turned away, and that nothing secret is logged.
