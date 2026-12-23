# Repository workflow for agents

- Use pull requests for all changes, including documentation and infrastructure. Never push directly to `development` or `main`.
- Start ordinary feature, fix and docs branches from current `development` and target `development`. Release by opening a PR from `development` into `main`.
- Follow the [merge strategy](CONTRIBUTING.md#merge-strategy). Squash feature, fix and docs PRs into `development` and hotfix PRs into `main`. Use a merge commit for releases from `development` into `main`. Never squash or rebase a release or sync PR.
- For an urgent production incident or broken release, start `hotfix/<short-description>` from the latest `origin/main` and open a focused PR directly into `main`. Follow the [hotfix procedure](CONTRIBUTING.md#hotfixes). Keep unrelated development work out of the PR.
- Run relevant checks before opening any PR and report the results in its description. Hotfixes require the usual checks and review.
- Immediately after a release or hotfix merges, open a PR from `main` back into `development` before merging further development work. Merge the sync PR with a merge commit. Do not squash or rebase it. If the up-to-date rule blocks a direct sync, create a short-lived branch from current `development`, merge `main` into it, then merge that branch into `development` by PR with a merge commit.
