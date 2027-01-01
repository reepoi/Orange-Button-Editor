# The site

## Files and one function {#site}

@code infra/README.md

The dev site is the built app as static files, and one small function for signing in with GitHub.
There is no other server: the taxonomy is edited in the browser, and saved from there straight to GitHub (deck 12).
The README has the steps to set it all up; this deck says why the pieces are as they are.

@code infra/modules/site/main.tf

Terraform describes the site: a private S3 bucket holds the files, and CloudFront is the only one that can read it.
Everything is served from one address, with `/auth/token`, `/auth/refresh` and `/auth/signout` going to the function.
So the function needs no CORS, and its cookie belongs to the editor's own site.

@code infra/modules/site/pages.js::handler

The app's routes are not files, so CloudFront answers each with `index.html`, and Elm reads the URL (deck 00).
A ref can have a dot in it, such as `v2.0`, so a dot does not mean a file.
Files under `/assets/` do not pass through here: a missing one stays an error.

## What the page may do {#policy}

@code infra/modules/site/csp.txt

The Content-Security-Policy lets the page run only its own scripts and call only its own site and api.github.com.
That matters because the page's scripts can read the GitHub token (deck 12).

@code vite.config.mjs

`vite preview` sends the same policy, read from the same file, so the browser tests fail on anything it would block.
`SITE=dev` builds the editor with the dev site's OAuth app; its client ID is in one file, which Terraform reads too.

## The function's surroundings {#function}

@code infra/modules/site/auth.tf

The function has an address of its own, but AWS accepts only calls that this CloudFront distribution has signed.
At most five run at once, so a flood of requests can block signing in while it lasts, but cannot run up costs.
The OAuth app's secret is typed into AWS by hand; Terraform knows only its name, so it is never in the state.

@code auth/lambda.cljs

The function reads the secret when it first needs it, and keeps it in memory.
What it does with it is in deck 12.

# Deploying

## From a push to the site {#workflow}

@code .github/workflows/dev.yaml

Every push to `elm-rewrite` runs all the tests, then deploys.
The build that the browser tests ran against is the one uploaded; nothing is built again.
Only the branch's newest commit is deployed, so a slow or repeated run of an older one cannot put the site back.
A pull request from a branch of the same repository gets a Terraform plan in place of a deploy.

@code .github/actions/infra/action.yaml

What the plan and deploy jobs share.
Babashka is downloaded and checked against a checksum, and the actions used are pinned to exact commits, as these jobs can sign in to AWS.

@code infra/ci.clj::upload

The hashed assets go first and `index.html` last, so no visitor gets a page whose files are not there yet.
Older assets stay, for tabs opened before the deploy.
It refuses a file that `pages.js` would hide or whose type it does not know, before anything is sent.

@code infra/ci.clj::check

The deploy succeeds only once CloudFront serves this very build, at one of the app's routes.

## Who may deploy {#access}

@code infra/bootstrap/main.tf

An administrator applies this part by hand, once: the bucket for Terraform's state, GitHub's sign-in to AWS, and each site's certificate and roles.
GitHub keeps no AWS key: each job proves which repository and branch it runs for, and gets a sign-in that soon ends.

@code infra/modules/access/main.tf

There are two roles for the workflow: one that only reads, to plan, and one that deploys, which AWS gives only to the `elm-rewrite` branch.
The function has a role of its own, which can read its secret and write its log.
The deploy role can give that role to the function but not change it, so a deploy cannot widen what the function may do.

@code infra/dev/main.tf

The dev site is these modules with its names filled in.
`use_hostname = false` serves it at CloudFront's own address until its certificate is issued.

# Tests

## The parts a browser test cannot reach {#tests}

@code tests/pages_function.test.mjs

Every route is `index.html`, with a dot in it or not, and the icon is itself.

@code tests/exchange.test.mjs

The sign-in function, with a fake GitHub (deck 12).
