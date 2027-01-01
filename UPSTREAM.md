# Royal Glow WACRM maintenance

Royal Glow maintains a public fork of [ArnasDon/wacrm](https://github.com/ArnasDon/wacrm). Company and customer data, credentials, and private deployment configuration belong in their designated service stores. The upstream copyright notice and MIT license are in [LICENSE](LICENSE).

## Branches

| Branch | Purpose |
| --- | --- |
| `main` | Exact upstream mirror. Only fast-forwards from upstream. |
| `dev` | Default branch, Royal Glow customizations, and integration CI. |
| `prod` | Reviewed production releases. Coolify uses this branch. |
| `feature/*`, `fix/*` | Salon-specific changes proposed to `dev`. |
| `sync/upstream` | Reserved for the automated upstream synchronization PR. |
| Other `sync/*` | Manual, reviewed resolution of upstream conflicts. |

GitHub runs scheduled workflows from its default branch. Keeping `dev` as default lets `main` mirror upstream exactly. The synchronization runs every six hours at minute 17 UTC and can be run from the Actions tab on `dev`. GitHub can disable scheduled workflows in inactive public forks. Check the workflow state in Actions if its run history stops. [GitHub schedule behavior](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)

## Sync and review

1. Review the automation's PR into `dev`. Its body and the workflow summary record the latest integrated and proposed upstream SHAs. Verify the integrated SHA at any time with `git fetch origin main dev` followed by `git merge-base origin/main origin/dev`.
2. Inspect upstream release notes, breaking changes, database changes, and security fixes. The CI workflow tests the PR merge with the lint, typecheck, unit test, and build commands. It replays migrations against isolated Supabase when the PR changes the Supabase tree. On an automated PR, look for the **Royal Glow upstream integration** commit status, which links to the dispatched CI run. GitHub may separately show its approval-required native PR run. [GitHub token trigger rules](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow)
3. Merge with **Create a merge commit** after checks and review. If the PR has conflicts, create `sync/resolve-<first-seven-characters-of-upstream-sha>` from `dev`, run `git merge --no-ff origin/main`, resolve and test, and open a replacement PR into `dev` referencing the original. Close the superseded PR. The workflow checks the replacement's ancestry before skipping a duplicate. Keep `sync/upstream` reserved for automation.

### Upstream workflow changes

GitHub's Actions token cannot write `.github/workflows/`. When the sync reports a workflow change, review the diff in a trusted local checkout with `origin` pointing to the Royal Glow fork and `upstream` to ArnasDon/wacrm. Use an authenticated maintainer session authorized to update workflows. Confirm that both mirror branches are ancestors of the reviewed revision before pushing. Stop if either ancestry check fails.

```bash
git fetch origin main sync/upstream
git fetch upstream main
git diff origin/main upstream/main -- .github/workflows/
git merge-base --is-ancestor origin/main upstream/main
git merge-base --is-ancestor origin/sync/upstream upstream/main
git push --atomic origin upstream/main:refs/heads/main upstream/main:refs/heads/sync/upstream
gh workflow run royal-glow-upstream.yml --ref dev
```

Check the integration PR and CI results. Keep the workflow credentials in the maintainer session.

The old [Royal Glow deployment archive](https://github.com/royalglowsalonspa/wacrm-archive/blob/main/DEPLOYMENT-ORACLE-COOLIFY.md) is a reference with independent history. This fork carries the archive's relevant operations ideas, including hosted Supabase, an ARM64 Docker build, and authenticated background jobs. The active deployment uses the current WACRM schema and Coolify proxy on the existing Mumbai VM.

## Production promotion and rollback

1. Open a PR from `dev` to `prod`. The repository owner configures an enforced `prod` rule requiring a PR, an independent write-access review, the **Royal Glow production gate** check, current branch verification, stale-approval dismissal, and protection against deletion and force pushes. Use merge commits for releases and upstream integration. Add a separate deletion and force-push restriction to `main` that still permits synchronization fast-forwards. Turn on GitHub Actions PR creation in the repository settings.
2. When database changes are present, read the SQL, test against a clean database and a staging restore, take an encrypted off-instance backup, and verify the tested migration sequence before approving the promotion. Apply required backward-compatible schema changes through Supabase migration tooling before merging. Plan an explicit maintenance and restore window for incompatible changes. Do not run schema updates automatically from the production build.
3. Merge the approved PR. The production workflow queues the current `prod` SHA through Coolify's HMAC-signed GitHub webhook. Configure the GitHub `production` environment to allow only `prod`, and store the same generated `COOLIFY_WEBHOOK_SECRET` in that environment and the WACRM application. The proxy should route only `POST /webhooks/source/github/events/manual` on the public CRM hostname to the private Coolify instance. Keep the rest of the Coolify interface behind SSH. Set the Coolify Git source to this fork and `prod`, enable webhook deployments, and keep previews disabled. [Coolify manual Git webhooks](https://coolify.io/docs/applications/deployments/manual-webhooks)
4. In Coolify, check that the requested SHA finished and the container is healthy on port 3000. Verify HTTPS, sign-in, and `/api/health` returning `database: ok`. The workflow confirms queuing. Coolify records build and deployment outcomes.
5. If the application rollback is schema compatible, redeploy the last healthy production image in Coolify, then open a reviewed revert PR so Git again reflects the deployed revision. Use the tested Supabase restore procedure for schema or data incidents with a coordinated downtime window. Back up the database, private media, and encryption keys together.

Keep brand metadata and the monogram in [src/lib/brand.ts](src/lib/brand.ts). Keep feature changes at the application's existing module boundaries. The stored user-selected themes and upstream localization remain available.

## Security checks

The release workflow compares the candidate with its first parent before it can queue Coolify. The pull request check compares the merge candidate with the current target branch. Both run native ARM64 image builds with synthetic configuration and scan dependencies, image packages and configuration with Trivy. CodeQL compares JavaScript and TypeScript security findings. Secret detection fails on a match and keeps the raw result out of logs and artifacts. A daily workflow scans the production branch independently of promotions.

The gate fails on new high or critical findings, including severity increases and additional affected occurrences. The full package and source reports remain available in Actions. Confirm the deployed image and rescan it after release before closing a finding. Review changes to scanner inputs and release workflows through the independent production review.

## Salon booking synchronization

The [n8n workflow export](ops/n8n/royal-glow-booking-sync.json) reads the scoped website booking view every five minutes. Bind the read-only Neon credential to `royal_glow_integration.booking_contact_feed` and use a WACRM API key with only `bookings:sync`. The endpoint writes booking deals to the `Salon Bookings` pipeline and requires the `Booking details received` and `Appointment confirmed` stages. It uses the booking identifier and revision to make retries safe. For each booking, the source may supply the display name and an unshared, normalized Indian mobile. WACRM uses an exact match within the workspace or creates a contact when needed. Deals with missing or shared numbers still sync, and existing contact associations and names are preserved. n8n keeps execution payloads out of saved history. The workflow performs no messaging.

Apply the accompanying backward-compatible migration after an encrypted backup and a restore check. The first published run considers upcoming active bookings. Later runs process new revisions and replay two minutes of the source change window. The cursor advances only after WACRM acknowledges every booking in a page. WACRM ignores exact replays and older revisions and reports conflicting revisions. For rollback, disable the n8n workflow before reverting the application release.
