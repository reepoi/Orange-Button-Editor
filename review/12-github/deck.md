# GitHub

## Signing in {#sign-in}

@code bridge/github.cljs::taxonomy-repo

The taxonomy repository is where main opens from and pull requests are opened
against. It is set at build time, and defaults to a fork while saving is tested.

@code bridge/github.cljs::sign-in!

For now a person pastes a personal access token; sign-in through the
token-exchange function comes later. The bridge checks it by asking GitHub whose
it is, and keeps it in memory only. It never reaches Elm, so a reload signs out.

@code bridge/github.cljs::request

Every call goes straight to api.github.com, which accepts any origin. A failure
says what to do about it: a refused token, a missing file, a rate limit.

@code src/Main.elm::update.OpenSave

Save asks to sign in first, then goes on to the save form.

## Opening a branch {#open}

@code src/Route.elm::gitHubSource

`/gh/{owner}/{repo}/tree/{ref}` names a branch, tag or commit. A ref can hold
slashes, so it is the rest of the path, read by hand.

@code bridge/github.cljs::open-text

The ref is resolved to its commit first, and the file read at that commit, so a
save builds on exactly what was opened. The YAML is read if the branch has it,
else the JSON it was converted from.

@code bridge/bridge.cljs::source-text

The workspace keeps the repository and commit it came from.

@code src/Main.elm::sourceFormView

The start screen opens from GitHub through three fields, owner, repository and
ref, filled at first with the taxonomy repository and main.

@code src/Main.elm::sourceSuggestions

Each field has a dropdown: owners are the taxonomy repository's, the person
signed in and the owners of its forks; repositories the taxonomy repository or
the owner's fork; refs the repository's branches, its default first, then tags.
Typing narrows the list. Choosing an owner fills in their fork and its default
branch.

@code bridge/github.cljs::forks

The forks are asked for once, a hundred to a call, and a repository's branches
and tags once each, so typing costs no calls: without a token GitHub allows
sixty an hour.

@code src/Main.elm::gitHubLink

A link to a branch pasted into any field fills all three.

@code src/Main.elm::gitHubTitle

The tab is titled with the branch, or owner:branch for a fork.

## Saving as a pull request {#save}

@code bridge/github.cljs::save!

The export is committed as Master-OB-OpenAPI.yaml, beside any JSON, through the
Git Data API: a blob, a tree on the base commit's tree, a commit, and the new
branch. Someone with write access saves to a branch of the taxonomy repository;
anyone else to their fork.

@code bridge/github.cljs::fork-of

A fork is made if there is none. GitHub makes it in the background, so the
editor waits until it answers.

@code bridge/bridge.cljs::pull-request-body

The pull request's description is the change log, as the Changes view shows it.

@code src/Main.elm::stamp

The branch name defaults to the time, so it is unlikely to be taken; a taken one
is refused before a pull request is opened.

# Tests

## A fake GitHub {#tests}

<!-- at e2e/github.spec.mjs from "async function gitHub" until "const sent =" -->
@code e2e/github.spec.mjs:31-93

The browser tests answer for api.github.com in the page and record what the
editor sent, so they never call GitHub: opening main from its JSON, a refused
token, a taken branch, saving with write access and through a fork, signing out,
and a branch still in the format from before the YAML conversion.
