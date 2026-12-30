#!/usr/bin/env bash
# Lightsail stores at most 150 images per container service, a fixed quota,
# and rejects uploads beyond it. Keep the newest ones for rollbacks (as many
# as the deployment versions that Lightsail keeps) and delete the rest.
set -euo pipefail
service=ls-prod
keep=50

# Normally among the newest, but not after a rollback.
in_use=$(aws lightsail get-container-services --service-name $service --output json |
  jq -c '[.containerServices[0] | .currentDeployment, .nextDeployment | .containers[]?.image]')

old=$(aws lightsail get-container-images --service-name $service --output json |
  jq -r --argjson keep $keep --argjson in_use "$in_use" \
    '.containerImages | sort_by(.createdAt) | reverse | .[$keep:][].image | select(IN($in_use[]) | not)')

for image in $old; do
  echo "Deleting $image"
  aws lightsail delete-container-image --service-name $service --image "$image" > /dev/null
done
