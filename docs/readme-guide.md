# Where README guidance belongs

Use this guide when adding or moving documentation. A README should help a
reader understand the directory they are viewing and take the next useful
step. Put detailed guidance beside the part of Oxbow that owns it; use the
repository README to introduce the whole project and link to those details.

## Choose the owner before writing

| Information | Put it in | Example |
| --- | --- | --- |
| What Oxbow does, how to download it, a short local start, where to contribute | [`README.md`](../README.md) | Link to the backend deployment guide rather than copy its AWS procedure. |
| Mobile setup, build, or app-specific behavior | [`app/README.md`](../app/README.md) or a focused guide linked from it | Explain an Android-only setup step there. Keep release operations in [`docs/android-releases.md`](android-releases.md). |
| Project backend setup, server settings, photo processing, and operator choices | [`backend/README.md`](../backend/README.md) | Explain the built-in WebP 90 aligned previews here, with measured context. |
| Terraform resources and their operational limits | [`infra/aws/README.md`](../infra/aws/README.md) | Explain the WAF rule or state bucket here; link to backend operator steps. |
| A longer task shared across components | A focused file in `docs/`, linked from the relevant README | Put a backup procedure in `docs/operations/`, then link to it. |
| API request, response, or status contract | [`api/openapi.yaml`](../api/openapi.yaml) | Document a new error response in the contract; explain operator policy in the backend README. |

Start at the nearest existing README. If a topic crosses areas, write the
authoritative explanation where its behavior or configuration is owned, then
add a short link where another reader would look for it. Avoid keeping two
independent copies of values, commands, or recommendations. Create another
README only when a directory has its own audience and enough setup or usage
information to justify one.

## Write for someone arriving at that directory

1. Begin with one or two sentences saying what the component does and who the
   instructions are for. Use descriptive headings so a reader can scan to a
   task.
2. Put the shortest working path first. Give prerequisites, commands from a
   stated working directory, expected result, and a link to recovery or deeper
   detail where needed. Keep commands copyable and in the order they run.
3. Explain settings beside the workflow they affect. State defaults, units,
   allowed values, and consequences only after checking the current source and
   examples. Distinguish a recommendation from a requirement.
4. For measurements, name the device, connection, sample, and conditions.
   Describe results as observations when conditions differ; do not promise
   those timings for every project.
5. Use relative Markdown links for files in this repository. Check that
   headings, links, and commands still work after editing. Update the owning
   README when the related code or procedure changes.

For example, the built-in WebP 90 behavior belongs in `backend/README.md` because
the project backend serves aligned photos. The root README can point to the backend guide for deployment; it
does not need to repeat the compression comparison. Likewise, `infra/aws/README.md`
explains what the WAF resource does, while `backend/README.md` explains the
setting an operator uses to enable or disable it.

This layout follows [GitHub's README guidance](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-readmes),
which treats the root README as a project entry point and recommends relative
links, and [Google's README guide](https://github.com/google/styleguide/blob/gh-pages/docguide/READMEs.md),
which places a README at the top of the code area it describes. The [18F
guide](https://github.com/18F/open-source-guide/blob/18f-pages/pages/making-readmes-readable.md)
also recommends separate, tested instructions for using and developing a
project. This repository's file ownership above is the rule to follow when
those general examples differ.
