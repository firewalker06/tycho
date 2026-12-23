<!--
This template is for every Tycho Next pull request: bug fixes, features, docs and parity work.
Keep each section short. If a section does not apply, replace it with one line that says why,
for example: Screenshots: not applicable, no UI change.
Replace every uppercase placeholder and delete these comments before you publish.
-->

## What

One to three sentences about the change from the user's point of view.

Refs #ISSUE <!-- Use "Fixes #ISSUE" only when every acceptance criterion is met. -->

## Why

The problem or requirement. For a bug, state the observed behavior on the base revision and how to reproduce it.

## How

<!--
How is a short overview of the approach, not the diff. Link to the code at the pushed commit
instead of explaining it line by line. Screenshots belong here.
-->

- [Short description](https://github.com/firewalker06/tycho/blob/COMMIT_SHA/path/to/file#L10-L20)
- Tests: [test name or file](https://github.com/firewalker06/tycho/blob/COMMIT_SHA/path/to/test)
- Intentional differences or limitations, if any.

### Screenshots

<!--
Required for every UI change. For a change without UI, replace this section with one line:
Screenshots: not applicable, no UI change.
Use one captioned table for each state and viewport. Each column is one application or revision.
Upload the images as GitHub attachments, in the browser or with gh --attach. Do not commit them.
For parity work, use the three columns below. For other UI changes, remove the Tycho column.
Each image alt text gives the application, revision, viewport and state.
-->

**STATE, WIDTH x HEIGHT**

| Tycho | Tycho Next (Before) | Tycho Next (After) |
| --- | --- | --- |
| ![Tycho REV, WxH, STATE](URL) | ![Tycho Next REV, WxH, STATE](URL) | ![Tycho Next REV, WxH, STATE](URL) |

## Verification

<!--
The signoff status on the exact head commit is the CI evidence for merge.
Contributors can open a PR without signoff. If signoff is pending, report the result of bin/ci --no-signoff.
Do not list the checks that the signoff suite runs. Do not add manual control checks.
A trusted maintainer must review each new head and run bin/ci again before merge.
-->

- CI: `bin/ci` posted `signoff/tycho-next-ci`, which is green on `COMMIT_SHA`. See [Local CI signoff](https://github.com/firewalker06/tycho/blob/next/docs/LOCAL_CI.md).
- If signoff is pending, replace the CI line above with the result of `bin/ci --no-signoff` and the commit tested.
- Checks that are not in the signoff, with the command and the result.
- Checks that were skipped, and why.
