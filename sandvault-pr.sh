#!/usr/bin/env bash
# Push the current branch to origin and open a draft PR against upstream (Homebrew/homebrew-core).
set -Eeuo pipefail

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
UPSTREAM_OWNER="Homebrew"
UPSTREAM_REPO="homebrew-core"
ORIGIN_OWNER="webcoyote"

if [[ "${BRANCH}" == "main" ]]; then
  echo "ERROR: You are on the main branch. Switch to a feature branch first." >&2
  exit 1
fi

# Ensure the branch is pushed to origin
echo ">>> Pushing ${BRANCH} to origin"
git push -u origin "${BRANCH}"

# Build PR title from the commit(s) on this branch
COMMIT_SUBJECT="$(git log --format='%s' main..HEAD | head -1)"
PR_TITLE="${COMMIT_SUBJECT}"

# Build the PR body with the template filled out
PR_BODY="$(cat <<'BODY'
-----

- [x] Have you followed the [guidelines for contributing](https://github.com/Homebrew/homebrew-core/blob/HEAD/CONTRIBUTING.md)?
- [x] Have you ensured that your commits follow the [commit style guide](https://docs.brew.sh/Formula-Cookbook#commit)?
- [x] Have you checked that there aren't other open [pull requests](https://github.com/Homebrew/homebrew-core/pulls) for the same formula update/change?
- [x] Have you built your formula locally with `HOMEBREW_NO_INSTALL_FROM_API=1 brew install --build-from-source <formula>`?
- [x] Is your test running fine `brew test <formula>`?
- [x] Does your build pass `brew audit --strict <formula>` (after doing `HOMEBREW_NO_INSTALL_FROM_API=1 brew install --build-from-source <formula>`)? If this is a new formula, does it pass `brew audit --new <formula>`?

-----

- [x] AI was used to generate or assist with generating this PR. *Please specify below how you used AI to help you, and what steps you have taken to manually verify the changes*.

Claude Code assisted with formula packaging. Build, test, and audit were run locally on macOS by both AI and human.

-----
BODY
)"

echo ">>> Creating draft PR: ${PR_TITLE}"
gh pr create \
  --repo "${UPSTREAM_OWNER}/${UPSTREAM_REPO}" \
  --head "${ORIGIN_OWNER}:${BRANCH}" \
  --title "${PR_TITLE}" \
  --body "${PR_BODY}" \
  --draft

echo ">>> Done"
