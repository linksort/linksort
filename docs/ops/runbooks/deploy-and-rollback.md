# Deploy and rollback

**Use when:** shipping a change, checking that a merge reached production,
or undoing a bad release.

**Needs:** GitHub access, AWS CLI, `jq`. Verification is read-only. A merge
to `main`, a manual deployment and a rollback all **change production**. Rule 1
of [the operations guide](../README.md) says which of them are authorized in
advance (proven bug fixes, and rolling back a bad release to a known-good,
compatible image) and which need the owner's approval.

## How a release happens

Merging to `main` (or pushing to it) starts CircleCI:

1. `test` runs the Go tests.
2. `build_and_upload` builds `docker/main.Dockerfile` and pushes the image
   with the label `ls-full-<first 8 of the git SHA>`.
3. `deploy` creates a deployment from the newest image and the newest
   deployment's environment, sets `RELEASE` to the git SHA, and polls for up
   to ten minutes.

`.circleci/web-scope.sh` decides whether a push needs the web pipeline. When
the whole change range touches only the paths that script excludes
(client-only directories and documentation Markdown), all three jobs stop
early and report success without testing, building or deploying. Mixed
changes, published Markdown in `splash/content/` and ranges the script
cannot determine all run the pipeline. `[skip ci]` in the newest commit
message of a push skips CircleCI entirely and leaves no statuses. In both
cases nothing is deployed.

Lightsail starts the new container beside the old one and moves traffic when
`GET /` returns 200 twice. If the new container fails to start or never
becomes healthy, the deployment ends as `FAILED` and the old one keeps
serving.

A release usually reaches `ACTIVE` within ten minutes of the merge.

## Before merging

- The pull request's `ci/circleci: test` status is green and the branch is
  up to date with `main`.
- Front-end changes: run `CI=true yarn test` in `frontend/` yourself. CI does
  not.
- New environment variables are already present in production. The deploy
  job copies the existing environment, so a variable the code requires but
  production lacks will break the release. Add it first; see
  [Configuration and secrets](configuration.md).
- No deployment is in flight (check 2 of the [health check](health-check.md)
  shows `next: null`) and no other `main` pipeline is running.
- The newest deployment is the `ACTIVE` one. The deploy job copies the
  environment of the newest deployment even if that one `FAILED`. After a
  failed deployment, compare its variable names with the active one
  ([Configuration and secrets](configuration.md)) and settle any difference
  before the next merge.

## One deploy at a time

The deploy job takes "the newest image" and "the newest deployment" rather
than the ones belonging to its own commit. Two pipelines running together
can pair the wrong image with the wrong `RELEASE`, or fail with Lightsail's
"deployment in progress" error. Merge one pull request, wait for its `deploy`
job to pass, verify, then merge the next. Do not re-run a lone `deploy` job
from an older pipeline: it would redeploy whatever image is newest now.

## Verify a release

```bash
R="--region us-east-1"
SHA=$(git ls-remote https://github.com/linksort/linksort.git refs/heads/main | cut -f1)

gh api repos/linksort/linksort/commits/$SHA/status \
  --jq '.statuses | map(.context + ": " + .state) | join(", ")'

aws lightsail get-container-service-deployments --service-name ls-prod $R --output json |
  jq -c '.deployments[:3][] | {version, state, createdAt, image: .containers.main.image}'
```

`$SHA` must be the commit you meant to ship; if `main` has moved on with
commits that skip the pipeline, use the commit you merged instead. The
release is live when the newest deployment is `ACTIVE` and its image is
`:ls-prod.ls-full-<first 8 of that SHA>.<n>`. Then run the
[health check](health-check.md), exercise the changed feature on
`https://linksort.com`, and watch Sentry for the new release for a few
minutes.

## When a deploy fails

1. Read the failing CircleCI job. `test` failures are code problems.
   `build_and_upload` failures are usually dependency or registry problems
   and are safe to re-run from the start of the workflow.
2. If `deploy` failed, look at the newest deployment:
   - `FAILED`: the container did not start or did not pass the health
     check. Production is still on the previous version. Read the container
     log (step 3), fix forward with a new commit, and do not re-run the job
     blindly.
   - `ACTIVATING`: still in progress. Wait; do not start another.
   - "deployment in progress" in the job output: another deployment was
     running. Wait for it, then re-run the whole workflow for the newest
     commit only.
3. Read the container output for the failed start with the two log commands
   in [Site down](site-down.md#container-output).

## Roll back

Prefer rolling forward: revert the offending commit in a pull request and
merge it. That goes through tests and leaves `main` matching production.

Use a direct rollback only when production is broken and a revert would be
too slow. **Changes production.** It creates a new deployment that reuses
the current configuration with an older image, so secrets stay current.

Check first that the older code is compatible with today's data and
settings: no new required environment variables, no data written in a shape
the old code cannot read. If that is unclear, ask the owner before rolling
back.

```bash
R="--region us-east-1"

# 1. Pick the target from retained images. Use the image string exactly.
aws lightsail get-container-images --service-name ls-prod $R --output json |
  jq -r '.containerImages[:8][] | [.image, .createdAt] | @tsv'
```

Fill in the three values, then run the block as one unit. It runs in a
subshell so that a failure cannot leave the temporary file behind or close
your shell.

```bash
(
  set -euo pipefail; set +x
  R="--region us-east-1"
  EXPECTED_ACTIVE=   # version number that is ACTIVE now
  TARGET_IMAGE=      # for example :ls-prod.ls-full-0123abcd.200
  TARGET_SHA=        # full 40-character git SHA of that image's commit

  [[ $TARGET_SHA =~ ^[a-f0-9]{40}$ && $TARGET_IMAGE == ":ls-prod.ls-full-${TARGET_SHA:0:8}."* ]] ||
    { echo "image and SHA do not match"; exit 1; }

  # The deployment JSON holds every secret. It goes to a private temporary
  # file, because the AWS CLI cannot read this input from a pipe, and the
  # trap deletes it however the block ends.
  umask 077
  TMP=$(mktemp)
  trap 'rm -f -- "$TMP"' EXIT

  aws lightsail get-container-services --service-name ls-prod $R --output json |
    jq -ce --argjson v "$EXPECTED_ACTIVE" --arg i "$TARGET_IMAGE" --arg r "$TARGET_SHA" '
      .containerServices[0]
      | select(.state == "RUNNING" and .nextDeployment == null)
      | .currentDeployment
      | select(.state == "ACTIVE" and .version == $v)
      | {serviceName: "ls-prod", containers, publicEndpoint}
      | .containers.main.image = $i
      | .containers.main.environment.RELEASE = $r' > "$TMP" ||
    { echo "not submitted: a deployment is in flight or the active version changed"; exit 1; }

  aws lightsail create-container-service-deployment $R \
    --cli-input-json "file://$TMP" --output json |
    jq -c '.containerService.nextDeployment | {version, state, image: .containers.main.image}'
)
```

Each deploy ends by deleting all but the 50 newest images
(`.circleci/remove-old-images.sh`), because Lightsail stores at most 150 and
rejects uploads after that. To go back further, revert in Git instead.

The guards make the command do nothing if a deployment is already in flight
or the active version is not the one you inspected. Afterwards verify as for
a release, tell the owner, and open the revert pull request so the next
merge does not redeploy the bad code. The revert is merged like any bug fix:
reproduced, shown to work, GREEN on the exact revision and CI passed.
Otherwise it needs the owner's approval.

A rollback does not restore data. The older server still ensures its own
indexes when it starts, but data the bad release wrote or damaged stays as
it is; see [Database, backups and restore](database-backup-restore.md).

## Deploying without CircleCI

Only if CircleCI is unavailable and the owner agrees. **Changes
production.** From a clean checkout of the commit to ship, with Docker and
the Lightsail control plugin (`lightsailctl`) installed:

```bash
(
  set -euo pipefail
  SHA=$(git rev-parse HEAD)
  docker build --platform linux/amd64 -t ls -f docker/main.Dockerfile \
    --build-arg REACT_APP_SENTRY_DSN="$REACT_APP_SENTRY_DSN" .
  aws lightsail push-container-image --region us-east-1 --service-name ls-prod \
    --image ls --label "ls-full-${SHA:0:8}"
)
```

Then submit a deployment with the rollback command above, using the image
string printed by the push as `TARGET_IMAGE` and `$SHA` as `TARGET_SHA`.
`REACT_APP_SENTRY_DSN` is the front end's public Sentry DSN, stored in
CircleCI.

## Capacity

**Changes production.** The service runs one `nano` node (0.25 vCPU,
512 MB). `micro` adds memory only; `small` is the first power with more CPU
(0.5 vCPU, 1 GB). List powers and prices with
`aws lightsail get-container-service-powers --region us-east-1`. To change
the power:

```bash
aws lightsail update-container-service --region us-east-1 \
  --service-name ls-prod --power small \
  --query 'containerService.{state: state, power: power, scale: scale}'
```

`--scale 2` instead adds a second node of the current power. More than one
node is safe only if nothing in the server depends on
in-process state; check before scaling out.
