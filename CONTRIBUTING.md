# Contributing to Tycho Next

Base changes on `next` and target that branch in your pull request.
Use CRuby 4.0.10 and Node.js 26. Follow the [source setup](README.md#start-from-source)
and [development guide](AGENTS.md).

Use synthetic projects and temporary state. Remove private paths, credentials,
agent transcripts and account details from logs and screenshots. Report
security problems through the [security policy](SECURITY.md).

Run the [source checks](README.md#verification) and include results for
affected behavior. Before you open a pull request, push your branch to `origin`
and run the full CI suite from a clean checkout:

```sh
bin/ci --no-signoff
```

This command runs the suites without posting a status to GitHub. You can open
a pull request without CI signoff. Use the
[pull request template](.github/PULL_REQUEST_TEMPLATE.md).

Before merge, a trusted maintainer must review the code, run `bin/ci` on the
final pushed head, and publish a successful `signoff/tycho-next-ci` status for
that exact commit. Repeat these steps for each new head. Follow
[Local CI signoff](docs/LOCAL_CI.md). Never run untrusted code with access to
signoff credentials.
