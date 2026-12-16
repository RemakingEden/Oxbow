# Repository workflow for agents

- Start changes on a feature, fix, or docs branch based on `development`.
- Submit every change, including documentation and infrastructure changes, as a pull request into `development`. Do not push commits directly to `development`.
- Release by opening a pull request from `development` into `main`. Do not push commits directly to `main`.
- After each release merges, open a pull request from `main` back into `development` to sync release history. Merge that sync PR with a merge commit; do not squash or rebase it. A separate sync branch is unnecessary.
- Run the relevant checks before opening a pull request, and report the results in its description.
