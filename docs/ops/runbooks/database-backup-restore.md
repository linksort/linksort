# Database, backups and restore

**Use when:** checking that backups are landing, recovering lost or damaged
data, or rebuilding the database host.

**Needs:** AWS CLI, `jq`. Checking backups is read-only. Every restore step
**changes production**, needs the owner's approval, and most need SSH to the
database host, which only the owner has.

**Status:** no restore has been rehearsed. The procedures below are written
from the backup script and the AWS documentation, not from a completed
drill. Rehearse on a scratch instance before relying on them, and correct
this file with what you learn.

## What exists

- **Daily logical dump:** `mongodump` of database `test`, one
  `YYYYMMDD_HHMMSS.tar.gz` per day in the backup bucket, arriving just
  after 02:00 UTC (confirm the schedule on the host). Not pruned. The
  dump is not a single consistent snapshot: a write that lands while it runs
  can be in one collection and not another.
- **Daily disk snapshot** at 00:00 UTC, seven kept. Crash-consistent image of
  the whole instance.
- If the newest backup is usable, the worst case for data loss is about a
  day.

Which one to use:

| Situation | Use |
| --- | --- |
| A user or a bug deleted or damaged some data | Logical dump, restored into a scratch database, then copy back what is needed |
| The database is corrupt or was dropped | Logical dump, full restore |
| The instance will not boot or its disk is damaged | Disk snapshot to a new instance. Automatic snapshots are deleted with the instance, so never delete `mongo` to start over |
| The instance and its snapshots are gone | New instance, install MongoDB, restore the logical dump |
| The snapshot is too old or also bad | New instance, install MongoDB, restore the logical dump |

## Check backups (read-only)

```bash
R="--region us-east-1"
BUCKET=$(aws lightsail get-buckets $R --query 'buckets[0].name' --output text)

# Newest archives. Expect one per day, sizes growing slowly.
aws s3api list-objects-v2 --bucket "$BUCKET" $R --output json |
  jq -r '.Contents | sort_by(.LastModified) | .[-7:][] | [.Key, .Size] | @tsv'

# Missing days over the whole history. Expect [].
aws s3api list-objects-v2 --bucket "$BUCKET" $R --output json |
  jq -c '[.Contents[].Key | select(test("^[0-9]{8}_[0-9]{6}[.]tar[.]gz$"))
      | .[0:8] | strptime("%Y%m%d") | mktime] | unique
    | [range(1; length) as $i | select(.[$i] - .[$i - 1] != 86400)
      | "gap after " + (.[$i - 1] | strftime("%Y-%m-%d"))]'

# Bucket size against its bundle.
aws lightsail get-buckets $R --output json | jq -c '.buckets[0] | {bundleId}'
aws s3api list-objects-v2 --bucket "$BUCKET" $R --output json |
  jq -c '{archives: (.Contents | length), gb: (([.Contents[].Size] | add) / 1e9)}'

# Disk snapshots. Expect seven, all Success, newest dated today (UTC).
aws lightsail get-auto-snapshots --resource-name mongo $R --output json |
  jq -r '.autoSnapshots[] | [.date, .status] | @tsv'
```

Signs of trouble: no archive for today by 03:00 UTC, an archive much smaller
than the previous day's, a snapshot that is not `Success`, or the instance
add-on no longer `Enabled`. A missing archive usually means the cron job
failed on the host (disk full, expired bucket keys, MongoDB down): tell the
owner, who can read the job's log over SSH.

A deeper check is worth doing from time to time, with the owner's approval
because it handles user data: download the newest archive to a scratch
machine, list it with `tar -tzf`, and confirm it contains
`test/users.bson`, `test/links.bson` and their metadata files with plausible
sizes. Delete the download afterwards; it contains every user's data.

## Restore from a logical dump

**Changes production.** Run on the database host unless noted.

1. Decide the scope with the owner: which archive, and whether to replace
   the whole database or recover specific documents.
2. Stop writes for a full restore. The simplest way is to make the app
   unavailable for the duration; agree on how with the owner first.
3. Take a manual snapshot so the current state can be recovered if the
   restore goes wrong, and wait until it is `available` (from a
   workstation):

   ```bash
   SNAP="mongo-pre-restore-$(date -u +%Y%m%d-%H%M)"
   aws lightsail create-instance-snapshot --region us-east-1 \
     --instance-name mongo --instance-snapshot-name "$SNAP" \
     --query 'operations[].status' --output text
   aws lightsail get-instance-snapshot --region us-east-1 \
     --instance-snapshot-name "$SNAP" --query 'instanceSnapshot.state' --output text
   ```

4. Check free disk space (`df -h`). The archive, its extracted dump and the
   restored data all need room on a 20 GB disk shared with the live
   database.
5. Fetch and unpack. Stop at the first error:

   ```bash
   set -euo pipefail
   KEY=20261221_020001.tar.gz            # the archive chosen in step 1
   BUCKET=                               # as in the backup script on this host
   WORK=$(mktemp -d)
   aws s3 cp "s3://$BUCKET/$KEY" "$WORK/$KEY"
   tar -tzf "$WORK/$KEY" | head           # paths start with tmp/tmp.XXXX/<timestamp>/test/
   tar -xzf "$WORK/$KEY" -C "$WORK"
   find "$WORK" -type d -name test        # expect exactly one line
   DUMP=$(find "$WORK" -type d -name test)
   ls -la "$DUMP"                         # users, links, conversations, messages
   ```

   The backup script archives its temporary directory with the full path,
   which is why the dump sits several levels down.

6. Always restore into a scratch database first and look at it. Add the
   credentials the host uses:

   ```bash
   mongorestore --stopOnError --nsInclude='test.*' \
     --nsFrom='test.*' --nsTo='restore_check.*' "$(dirname "$DUMP")"
   ```

   Compare collection counts in `restore_check` with `test` and with what
   the owner expects. For targeted recovery, copy the needed documents from
   `restore_check` into `test` by hand and stop here.

7. For a full replacement, with writes stopped:

   ```bash
   mongorestore --stopOnError --drop --nsInclude='test.*' "$(dirname "$DUMP")"
   ```

   `--drop` replaces each collection that is in the dump. A collection that
   exists in the database but not in the dump is left as it is.
   `mongorestore` rebuilds indexes from the dump's metadata, and the server
   also ensures its own indexes when it starts (`db.SetupIndexes`).

8. Clean up: `rm -rf "$WORK"`, and drop `restore_check`.
9. Verify: bring the app back if it was stopped, run the
   [health check](health-check.md), sign in, open a link, save a link.

## Rebuild the host from a disk snapshot

**Changes production.** From a workstation.

```bash
R="--region us-east-1"
aws lightsail get-auto-snapshots --resource-name mongo $R --output json |
  jq -r '.autoSnapshots[] | [.date, .status] | @tsv'

# Bundles that can be used; the original bundle is retired.
aws lightsail get-bundles $R --output json |
  jq -r '.bundles[] | select(.isActive and .ramSizeInGb <= 1 and (.supportedPlatforms | index("LINUX_UNIX")))
    | [.bundleId, .ramSizeInGb, .diskSizeInGb, .price] | @tsv'

RESTORE_DATE=    # a date listed above with status Success
BUNDLE_ID=       # a bundle listed above with at least the same disk size
aws lightsail create-instances-from-snapshot $R \
  --instance-names mongo-restored --availability-zone us-east-1a \
  --source-instance-name mongo --restore-date "$RESTORE_DATE" \
  --bundle-id "$BUNDLE_ID" --query 'operations[].status' --output text
```

Then:

1. Confirm the new instance's firewall does not expose the database port,
   and note its private address:

   ```bash
   aws lightsail get-instance --instance-name mongo-restored $R --output json |
     jq -c '.instance | {state: .state.name,
       ports: [.networking.ports[] | {fromPort, toPort, protocol, accessFrom}]}'
   ```

   Read the private address when you need it for the connection string,
   without writing it down anywhere:
   `aws lightsail get-instance --instance-name mongo-restored $R --query 'instance.privateIpAddress' --output text`

2. Over SSH, confirm MongoDB started and the replica set has a primary. A
   replica set remembers its member's host name; if it was configured with
   the old private address, it needs `rs.reconfig` with the new one before
   it will accept writes.
3. The restored host has the backup cron job too. Make sure only one host
   uploads backups: stop the old instance, or disable the job on one of
   them.
4. Data written after the snapshot is not on the new instance. If a newer
   logical dump exists, restore it now with the procedure above, before the
   app is pointed here and while nothing is writing.
5. Point the app at the new instance: change the host in `DB_CONNECTION`
   with the procedure in [Configuration and secrets](configuration.md). The
   private address of a new instance differs from the old one.
6. Re-create what does not come with a snapshot: the automatic snapshot
   add-on, and any alarms the old instance had (`aws lightsail get-alarms`).

   ```bash
   aws lightsail enable-add-on $R --resource-name mongo-restored \
     --add-on-request 'addOnType=AutoSnapshot,autoSnapshotAddOnRequest={snapshotTimeOfDay=00:00}'
   ```

7. Run the [health check](health-check.md), sign in and save a link.
   Confirm the next night's archive arrives from the new host.
8. Keep the old instance, stopped, until the owner agrees to delete it.
   Deleting it deletes its automatic snapshots; copy any that should
   survive to a manual snapshot first.
9. Update these runbooks if the instance name changed: the health check and
   incident commands name `mongo`.

## What only the host can tell you

These need SSH and are the owner's to run. They are the main unknowns in
this document. Keep the output private; record here only what an operator
needs and an outsider cannot use, such as the MongoDB major version and how
full the disk is.

```bash
cat /etc/os-release | head -2; uptime
free -h; swapon --show
df -h /
mongod --version | head -1
sudo grep -Ev '^\s*(#|$)' /etc/mongod.conf      # bind address, replica set, auth; private
crontab -l; sudo crontab -l                      # backup schedule and log file; private
```

## Improvements worth making

In rough order of value: rehearse a restore; alert when a day's archive is
missing; move the backup script and its schedule into this repository;
prune archives (for example keep 30 daily and 12 monthly) or enlarge the
bucket bundle; make the dump consistent (`--oplog` needs a dump of the whole
replica-set member instead of `--db test`, and `--oplogReplay` on restore);
add disk and memory monitoring on the host; move MongoDB data to its own
disk.
