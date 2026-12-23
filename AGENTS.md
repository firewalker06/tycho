# Tycho Next

## Before you change code

1. Find or create a [GitHub issue](https://github.com/firewalker06/tycho/issues). Read the acceptance criteria, discussion and related changes.
2. Trace the affected behavior in this checkout. Start at `app/server.rb` for request routing. Follow the handler to the state it reads or writes. For UI work, inspect the view, browser code and refresh path together.
3. Find the closest test in the [test guide](https://github.com/firewalker06/tycho/tree/next/test). Reuse the existing fixtures and helpers.
4. For a bug, reproduce it before editing. Add a regression test and run the same case after the fix. Check boundary cases. For example, test reconnect with one new message, a full page and more than one page of new messages.

## Ruby and Spinel

- Use CRuby 4.0.10 and its standard library, including OpenSSL. Follow the existing Ruby style. Use two spaces for indentation, a frozen string literal header and explicit `require_relative` calls for local files.
- Keep the host runnable with plain Ruby. Every required runtime dependency, including transitive dependencies, must work with the Spinel revision in `test/runners/build_spinel.sh`. This includes standard library features.
- Keep imports visible to Spinel. Preserve the build flags, including `--require-gate`. If a dependency fails to compile or run, use a compatible alternative.
- Keep test tools such as Playwright out of the host. Users should only need an external CLI when they use the corresponding feature.

## Verify changes

Run commands from the repository root. Check the working tree with `git diff --check` and staged changes with `git diff --cached --check`. For documentation changes, check links and run the affected examples.

Use CRuby 4.0.10 and Node.js 26. List the checks and select the groups and fixtures that exercise your change. The runtime example checks HTTP access and process behavior in the working tree.

```sh
ruby test/runners/verify_host.rb --list-groups
ruby test/runners/verify_host.rb --list-checks
ruby test/runners/verify_host.rb --target ruby --offline --group runtime
```

Omit `--offline` for browser tests. For example, use the [browser setup](https://github.com/firewalker06/tycho/tree/next#browser-checks) and the same `ci_dir` to check Conversation history. Set `TASK_CHROME` if this fixture needs a different Chrome executable.

```sh
ENTRY_PLAYWRIGHT="$ci_dir/browser-deps/node_modules/playwright" ruby test/runners/verify_host.rb --target ruby --group history --fixture test/browser/conversation_history_browser.cjs
```

For the local suites, follow the [verification instructions](https://github.com/firewalker06/tycho/tree/next#verification). Before opening a PR, push your branch to `origin` and run `bin/ci --no-signoff` from a clean checkout. Contributors can open a PR without signoff. Before merge, a trusted maintainer must review the code, run `bin/ci` on the final pushed head and publish a successful `signoff/tycho-next-ci` status for that exact commit. Follow [Local CI signoff](docs/LOCAL_CI.md). The host step in `test/runners/host_checks.rb` exports `app/` and `test/` from `HEAD`. Check that the commit includes your changes before you report results for that revision.

### UI changes and parity

Use the [Tycho design system](https://github.com/firewalker06/tycho/blob/next/docs/design-system/guide.html) for all UI work. Open `docs/design-system/guide.html` in a browser to check components and interaction states.

- For every UI change, verify the affected states at desktop and phone widths. Check the state after refresh or reconnect for missing or repeated actions and data. **Screenshots of Tycho Next are required.**
- For feature or UI parity work, **also capture screenshots of the current Tycho application**. Run Tycho and Tycho Next with equivalent data, at the same viewport size and in the same state. Label each image with the application, revision, viewport and state.
- Use `test/checks/parity_register.json` and `test/checks/parity_register/*.json` to find related tests. Record any difference between its reference revision, the issue and current Tycho. Historical screenshots do not satisfy the current Tycho requirement.
- Attach screenshots directly to the GitHub issue or pull request. Keep local copies under an ignored directory such as `build/`. Do not commit screenshots to Git. This rule also applies to screenshots for design reviews and parity issues. If you cannot capture or attach a required image, report the missing evidence and leave that check open.
- With write access to the repository, attach images from the command line with [`gh --attach`](https://docs.github.com/en/github-cli/github-cli/attaching-files-with-github-cli). Use GitHub CLI 2.103.0 or later. Check your access with `gh repo view firewalker06/tycho --json viewerPermission`. You need `WRITE`, `MAINTAIN` or `ADMIN`. Reference each local file in the Markdown body, for example in a comparison table. GitHub CLI replaces the path with the uploaded URL. Image paths in the body are relative to the body file. `--attach` paths are relative to the current directory. In this example, `build/pr.md` references `before.png` and `after.png`.

  ```sh
  gh pr edit PR_NUMBER --repo firewalker06/tycho --body-file build/pr.md --attach build/before.png --attach build/after.png
  ```

  `--body-file` replaces the whole description, so start from the current one. To append images only, omit `--body-file` and put the alt text after `#`, for example `--attach 'build/after.png#Tycho Next REV, WxH, STATE'`.

  Without write access, GitHub CLI rejects the upload. Add the images in the browser. If you cannot use a browser, give the local image paths to someone who can.

### Native builds

Native builds are optional for routine verification. If the task requires a native build, choose **one** platform that matches your environment, either macOS or Windows. Use the pinned Spinel compiler and exercise the affected behavior in the compiled host. Record the platform and results.

For example, after the [macOS compiler setup](https://github.com/firewalker06/tycho/tree/next#optional-native-build), run the same runtime check on both Ruby and the compiled host.

```sh
ruby test/runners/verify_host.rb --target both --offline --group runtime --spinel "$ci_dir/spinel/bin/spinel"
```

## Report results

Use the [pull request template](.github/PULL_REQUEST_TEMPLATE.md). Link the issue in the pull request. State what changed and why. In **How**, give an overview with links to the code at the pushed commit. Do not explain the diff in detail. Put screenshots in **How**, in captioned comparison tables. For parity work, use the columns Tycho, Tycho Next (Before) and Tycho Next (After). Identify remaining gaps. Use a closing keyword only when the change meets all acceptance criteria.

The `signoff/tycho-next-ci` status on the exact head commit is the CI evidence for merge. If signoff is pending, report the result of `bin/ci --no-signoff`. Do not list manual control checks. List only checks outside the signoff, and checks you skipped, each with the command and result. For each new head, a trusted maintainer must review the code and run `bin/ci` again. Follow [Local CI signoff](docs/LOCAL_CI.md).
