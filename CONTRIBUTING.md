# Contributing to Tycho Next

Base changes on `next` and target that branch in your pull request.
Use CRuby 4.0.10 and Node.js 26. Follow the [source setup](README.md#start-from-source)
and [development guide](AGENTS.md).

Use synthetic projects and temporary state. Remove private paths, credentials,
agent transcripts and account details from logs and screenshots. Report
security problems through the [security policy](SECURITY.md).

Run the [source checks](README.md#verification) and include results for
affected behavior. Use the [pull request template](.github/PULL_REQUEST_TEMPLATE.md).
A trusted maintainer must review the code before running [local CI](docs/LOCAL_CI.md)
on the pushed head. Never run untrusted code with access to signoff credentials.
