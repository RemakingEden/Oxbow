# Repository workflow for agents

- Start changes on a feature, fix, or docs branch based on `development`.
- Submit every change, including documentation and infrastructure changes, as a pull request into `development`. Do not push commits directly to `development`.
- Release by opening a pull request from `development` into `main`. Do not push commits directly to `main`.
- Run the relevant checks before opening a pull request, and report the results in its description.
