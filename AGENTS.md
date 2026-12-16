# Repository workflow for agents

- Start changes on a feature, fix, or docs branch based on `development`.
- Submit every change, including documentation and infrastructure changes, as a pull request into `development`. Do not push commits directly to `development`.
- Release by opening a pull request from `development` into `main`. Do not push commits directly to `main`.
- Immediately after each release merges, open a pull request from `main` back into `development`, before merging more work into `development`. Merge that sync PR with a merge commit; do not squash or rebase it. If `development` has already advanced and its up-to-date rule blocks a direct PR, create a short-lived branch from `development`, merge `main` into it, then merge that branch into `development` by PR with a merge commit.
- Run the relevant checks before opening a pull request, and report the results in its description.
