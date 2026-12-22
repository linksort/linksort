# Configuration and secrets

**Use when:** a release needs a new environment variable, a value must
change, or a secret must be rotated.

**Needs:** AWS CLI, `jq`. Listing names is read-only. Changing anything
**changes production**, restarts the app through a new deployment, and needs
the owner's approval, except restarting a confirmed stuck app. Secret values
come from the owner or the provider's dashboard; never from a chat log, an issue or this repository.

## Where configuration lives

- **Run-time settings:** the `environment` map of the active Lightsail
  deployment, container `main`. There is no other store. The CircleCI deploy
  job copies the map from the newest deployment, so a value set once
  persists across releases. CI never adds, removes or changes a variable
  other than `RELEASE`. "Newest" includes a deployment that `FAILED`: after
  a failed configuration change, submit a corrected one, or the next release
  will inherit the failed deployment's variables.
- **Build-time setting:** `REACT_APP_SENTRY_DSN`, set in CircleCI and baked
  into the front-end bundle.
- **CI credentials:** `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`, read
  by the jobs that use the CircleCI context `AWS`.
- **Host credentials:** whatever the backup job on the database instance
  uses to reach the bucket lives on that host.

[topology.md](../topology.md) lists the variables and what they do.

## List what is set (names only)

```bash
aws lightsail get-container-services --service-name ls-prod \
  --region us-east-1 --output json |
  jq -r '.containerServices[0].currentDeployment.containers.main.environment | keys[]'
```

To compare two deployments without revealing values:

```bash
aws lightsail get-container-service-deployments --service-name ls-prod \
  --region us-east-1 --output json |
  jq -c '.deployments[:2] | map({version, names: (.containers.main.environment | keys)})
    | {added: (.[0].names - .[1].names), removed: (.[1].names - .[0].names)}'
```

## Add or change a variable

**Changes production.** This creates a deployment identical to the active
one except for one variable. Do it before merging code that needs the
variable, and when no deployment is in flight.

```bash
(
  set -euo pipefail; set +x
  R="--region us-east-1"
  NAME=EXAMPLE_SETTING
  IFS= read -rs -p "Value for $NAME: " NEW_VALUE; echo

  umask 077
  TMP=$(mktemp)
  trap 'rm -f -- "$TMP"' EXIT

  aws lightsail get-container-services --service-name ls-prod $R --output json |
    NAME="$NAME" NEW_VALUE="$NEW_VALUE" jq -ce '.containerServices[0]
      | select(.state == "RUNNING" and .nextDeployment == null)
      | .currentDeployment | select(.state == "ACTIVE")
      | {serviceName: "ls-prod", containers, publicEndpoint}
      | .containers.main.environment[env.NAME] = env.NEW_VALUE' > "$TMP" ||
    { echo "not submitted: the service is not running or a deployment is in flight"; exit 1; }

  aws lightsail create-container-service-deployment $R \
    --cli-input-json "file://$TMP" --output json |
    jq -c '.containerService.nextDeployment | {version, state, image: .containers.main.image}'
)
```

To remove a variable, replace the last filter line with
`| del(.containers.main.environment[env.NAME])`.

Then wait for the new version to become `ACTIVE`
([Deploy and rollback](deploy-and-rollback.md), "Verify a release"), confirm
the name is listed, and exercise the feature that reads it.

The value is read without echo, handed only to `jq` through its
environment, written to a private temporary file that the trap deletes, and
never appears in a command line or in the output. The subshell ends with
the block, taking the variable with it. Do not adapt this to take the value
as an argument.

## Restart the app

**Changes production.** A deployment identical to the active one starts a
fresh container. When the container is confirmed stuck (it does not
answer, while the database and other dependencies are healthy), do this and tell
the owner. Otherwise ask first. The printed image must be the one that was already
active.

```bash
(
  set -euo pipefail; set +x
  R="--region us-east-1"
  umask 077
  TMP=$(mktemp)
  trap 'rm -f -- "$TMP"' EXIT

  aws lightsail get-container-services --service-name ls-prod $R --output json |
    jq -ce '.containerServices[0]
      | select(.state == "RUNNING" and .nextDeployment == null)
      | .currentDeployment | select(.state == "ACTIVE")
      | {serviceName: "ls-prod", containers, publicEndpoint}' > "$TMP" ||
    { echo "not submitted: the service is not running or a deployment is in flight"; exit 1; }

  aws lightsail create-container-service-deployment $R \
    --cli-input-json "file://$TMP" --output json |
    jq -c '.containerService.nextDeployment | {version, state, image: .containers.main.image}'
)
```

## Rotate a secret

General order: create the new credential at the provider while the old one
still works, deploy it with the procedure above, verify the feature, and
only then revoke the old credential. Record the date in the task, not the
value.

| Secret | Rotate at | Effect of rotating | Verify by |
| --- | --- | --- | --- |
| `APP_SECRET` | Generate a new random value | Outstanding password-reset links and open forms stop working until reloaded | Sign in, request a password reset |
| `DB_CONNECTION` | Add a second MongoDB user on the database host (needs SSH), deploy the new string, then remove the old user | None in that order | Sign in, open a link |
| `MAILGUN_KEY` | Mailgun dashboard | None | Request a password reset |
| `SENTRY_DSN`, `REACT_APP_SENTRY_DSN` | Sentry project settings | The front-end DSN changes only with the next image build | Trigger a test event |
| `ANALYZER_KEY` | Google Cloud console | None | Save a link, check its tags |
| `CONTEXT_DEV_API_KEY`, `STRING_API_KEY`, `DIFFBOT_TOKEN`, `IFRAMELY_KEY` | Provider dashboards | None; extraction falls back to the local pass on failure | Save a JavaScript-heavy page |
| CI AWS keys | IAM (a user can hold two keys), then CircleCI | None while both keys exist | The next real deploy succeeds; delete the old key after that |
| Backup credentials | Lightsail bucket access keys (two can exist), then the database host (needs SSH) | None while both keys exist | The next night's archive appears; delete the old key after that |

Users' API tokens are not configuration. A user gets a new token by
changing their password, which signs out their extensions and MCP clients.

## If a secret leaks

Treat any value that reached a log, a pull request, a chat or a terminal
recording as leaked. Tell the owner privately, rotate it with the table
above, and only then clean up the place it leaked to. Deleting the message
does not undo the leak.
