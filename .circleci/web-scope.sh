#!/usr/bin/env bash
# Use the last pipeline revision, not HEAD^: one push can contain many commits.
# An unknown range must never hide a server change. For a new feature branch
# compare the whole branch against main if the checkout includes it.
set -eu
base=${BASE_REVISION:-}
if [[ ! $base =~ ^[a-f0-9]{40}$ && -n ${CIRCLE_BRANCH:-} && $CIRCLE_BRANCH != main ]]; then
  base=$(git merge-base origin/main HEAD 2>/dev/null || true)
fi

# Only exclude known non-runtime paths. In particular, splash/content/*.md
# is published and docs/docs.go is compiled into the server. Disable rename
# detection so moving a server file into ios/ or ext/ still counts as a
# deletion. The browser extension (ext/) is packaged separately and is not
# part of the server image.
if [[ $base =~ ^[a-f0-9]{40}$ && $base != "$(git rev-parse HEAD)" ]] &&
   git merge-base --is-ancestor "$base" HEAD &&
   git diff --quiet --no-renames "$base" HEAD -- . \
     ':(exclude)ios/' ':(exclude)ext/' ':(exclude,glob)*.md' ':(exclude)splash/README.md' \
     ':(exclude,glob)docs/**/*.md' ':(exclude,glob)prompts/**/*.md' \
     ':(exclude,glob).impeccable/**/*.md' ':(exclude,glob).agents/**/*.md'; then
  echo skip
else
  echo run
fi
