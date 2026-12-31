# Deploying the editor

Pushes to `elm-rewrite` in `reepoi/Orange-Button-Editor` deploy to https://obeditordev.oballiance.org, once the tests pass (`.github/workflows/dev.yaml`).
Only the branch's newest commit is deployed, so to go back to an older one, revert on the branch rather than run its workflow again.
The site is static files in a private S3 bucket behind CloudFront.
Signing in with GitHub also needs one Lambda function, `auth/`, which CloudFront calls for `/auth/token`, `/auth/refresh` and `/auth/signout`.

| Folder | What it makes | Who applies it |
| --- | --- | --- |
| `bootstrap/` | The bucket for Terraform's state, GitHub's sign-in to AWS, the certificate, and the roles GitHub Actions uses | An AWS administrator, by hand |
| `dev/` | The dev site | GitHub Actions |
| `modules/` | The parts that `bootstrap/` and `dev/` are made of | |

## Setting up

This is done once, with Terraform 1.17 and administrator access to the OB Alliance's AWS account.

1. Check which account you are signed in to: `aws sts get-caller-identity`.
2. Make the roles, the certificate and the state bucket.
   The bucket does not exist yet, so first comment out the `backend "s3"` block in `infra/bootstrap/main.tf`:

   ```bash
   cd infra/bootstrap
   terraform init
   terraform apply
   ```

   If it says that GitHub's OIDC provider already exists, apply again with `-var create_github_provider=false`.
3. Put the `backend "s3"` block back, and move the state from your computer into the bucket:

   ```bash
   terraform init -migrate-state -backend-config="bucket=oballiance-terraform-state-<account number>"
   ```

   When `terraform plan` then says "No changes", delete the local `terraform.tfstate` and `terraform.tfstate.backup`.
4. At Wix, add the CNAME record that `terraform output certificate_record` shows, and leave it there, because the certificate renews through it.
   Wix may add `.oballiance.org` to the name itself; if so, leave that part out.
   Until it is there, `use_hostname = false` in `infra/dev/main.tf` serves the site at CloudFront's own address only, and steps 6 to 9 work without it.
5. Wait until the certificate is issued, then remove the `use_hostname` line:

   ```bash
   aws acm list-certificates --region us-east-1 --certificate-statuses ISSUED
   ```

6. On GitHub, register an OAuth app for this site only, with `https://<the site's address>/auth/callback` as a redirect URI for each address it has, wildcard matching off, and "Expire user access tokens" on.
   Put its client ID in `infra/dev/terraform.tfvars.json`, which Terraform and `vite.config.mjs` both read.
   Generate a client secret and store it, typing it at the prompt so that it is not in your shell's history:

   ```bash
   read -rs SECRET
   aws ssm put-parameter --region us-east-1 --type SecureString --name /ob-editor/dev/github-client-secret --value "$SECRET"
   unset SECRET
   ```

   To replace it later, add `--overwrite`, and then change something in the function's settings in `modules/site/auth.tf`, its `description` for example, as a running function keeps the secret it has read.
7. On GitHub, make an environment named `dev` (Settings, Environments), and under Deployment branches allow only `elm-rewrite`.
   To approve each deploy, add yourself there as a required reviewer.
8. On GitHub (Settings, Secrets and variables, Actions), set a repository secret `AWS_ACCOUNT_ID` to the account's number, and a repository variable `DEPLOY_DEV` to `true`.
   The workflow makes the roles' and the state bucket's names from the number, which GitHub hides in the public logs because it is a secret.
   Until `DEPLOY_DEV` is `true`, the workflow only runs the tests.
9. Push to `elm-rewrite`, or run the last workflow again.
   The deploy's summary shows the CloudFront address.
10. At Wix, add a CNAME record from `obeditordev` to that address.

## Changing the infrastructure

Edit `dev/` or `modules/site/` and open a pull request into `elm-rewrite` from a branch of the same repository.
The workflow run's summary shows the plan.
The merge applies it.

To plan locally with your own AWS sign-in:

```bash
npm run build:auth
cd infra/dev
terraform init -backend-config="bucket=oballiance-terraform-state-<account number>"
terraform plan -lock=false
```

`modules/site/csp.txt` is the site's Content-Security-Policy.
`vite preview` sends it too, so the browser tests run under it.

A change to `bootstrap/` or `modules/access/` is applied by hand, by an AWS administrator:

```bash
cd infra/bootstrap
terraform init -backend-config="bucket=oballiance-terraform-state-<account number>"
terraform apply
```

`.github/actions/infra/` is what the plan and deploy jobs share: it installs Terraform and Babashka, which runs `ci.clj`, and signs in to AWS.
Their versions are set there, and Babashka's checksum is beside it in `babashka.sha256`.
