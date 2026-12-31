# OB Editor

Welcome to the OB Editor project.
This document provides instructions for setting up and running the application both locally and using Docker.

## Online Editor

You can use the editor online at:
- [OB 2.0 Editor](https://obeditor.oballiance.org)

## Development

The editor is an Elm app (`src/`) with a small bridge written in squint (`bridge/`) to the taxonomy core (`core/`, see its README), which holds the taxonomy in SQLite compiled to WebAssembly.
Vite bundles them.

```bash
npm ci
npm run dev      # builds the core and the bridge, then serves the app with Vite
npm run build    # the static site, in dist/
npm test         # the core's tests, the bridge's, then the Elm tests
npm run test:e2e # builds the app, then drives it in headless Chromium (Playwright)
```

The browser tests in `e2e/` use the app as a person would: most files run their steps in order on one page, and the rest give each test a page of its own.
Playwright needs its Chromium once: `npx playwright install chromium`.

Edits travel from Elm to the core as JSON.
`core/test/fixtures/edits.json` holds one of each kind: the core tests apply them, and the Elm tests check that `Edit.encode` produces them exactly.

Requests from Elm to the bridge work the same way: `src/Request.elm` is the only code that writes them, and `tests/fixtures/requests.json` holds one of each kind.
The Elm tests check that it produces each one; `tests/bridge.test.mjs` sends each to the bridge and checks that the bridge reads every field sent, and no other.
Add a fixture and its Elm value with each new request.

While working on the bridge, run `npx squint watch` next to `npm run dev`.

### GitHub

The editor opens the taxonomy from GitHub, from a branch, tag or commit (`/gh/{owner}/{repo}/tree/{ref}`) or a pull request (`/gh/{owner}/{repo}/pull/{n}`), calling GitHub's REST API from the browser.
Saving commits to a branch; opening a pull request from it is a step of its own.
A pull request can be reviewed and merged in the editor, and edited: its author's saves commit onto its branch, anyone else's go to a new branch.
Sign in with GitHub, in a window of its own, or with a personal access token.
Signing in with GitHub gives the editor access to all your public repositories, lasts until you sign out or close the browser, and is shared by the browser's tabs.
It needs a GitHub OAuth app and the function in `auth/`, which holds the app's secret, so only a deployed site has it (see [infra/README.md](infra/README.md)).
`SITE=dev npm run build` builds the editor with the dev site's app; without `SITE`, as in development, only a token signs in.

The token is a fine-grained one with Contents and Pull requests set to Read and write on the taxonomy repository (or your fork of it), or a classic one with the `public_repo` scope.
The editor keeps a token in the tab's sessionStorage, so a reload stays signed in and closing the tab signs out; any script on the page could read it there, so give the token no more access than this.

The taxonomy repository is where main opens from, and where pull requests are listed from and opened against.
It is set at build time, and defaults to a fork for testing:

```bash
VITE_TAXONOMY_REPO=Open-Orange-Button/Orange-Button-Taxonomy npm run build
```

The browser tests answer for GitHub themselves (`e2e/github.spec.mjs`), so they never call it.

## Deployment

Pushes to `elm-rewrite` are tested and deployed to the dev site by GitHub Actions; `infra/README.md` says how that is set up.

## Docker Setup

Clone the repo to your local directory

```bash
git clone https://github.com/Open-Orange-Button/Orange-Button-Editor
```
Navigate to the OB Editor Code directory named "/Orange-Button-Editor"

Run pwd to confirm you are in the directory and use ls to ensure you can see all the files including the docker file.

```bash
pwd
ls
```

## Docker Deployment

To run the OB Editor locally using Docker, follow these steps:

1. **Ensure Docker is Installed**: Make sure Docker is installed and running on your machine.
   You can download it from [Docker's official website](https://www.docker.com/products/docker-desktop).

2. **Build the Docker Image**: Navigate to the root directory of your project and run the following command to build the Docker image:

3. **Build and run the Docker Container**: Start the container using Docker Compose at Port 3030:
   ```bash
   docker build -t obeditor-local .
   docker run -d -p 3030:80 obeditor-local
   ```
OR using Docker Compose (detached mode with -d)

  ```bash
   docker-compose up --build -d 
   ```

4. **Access the Application**: Open a web browser and go to `http://localhost:3030` to access the OB Editor.

5. **Stop the Container**: To stop the running container, use:

   ```bash
   docker-compose down
   ```
6. **View Logs**: To view the logs of the running container, use:

   ```bash
   docker-compose logs
   ```
By following these steps, you can run the OB Editor locally using Docker.
If you encounter any issues, please refer to the Docker documentation or seek further assistance.


---

This document is designed to help you quickly get started with the OB Editor, whether you're developing locally or deploying with Docker.
For any additional questions or support, feel free to reach out to the project maintainers.