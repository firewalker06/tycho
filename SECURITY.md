# Security Policy

Tycho is local-first software. It reads local project checkouts, launches local
CLI tools, stores logs on disk, and can expose a local JSON API through
`bin/tycho-next`.

## Supported Versions

Security fixes are handled on the default branch until formal releases begin.

## Reporting A Vulnerability

Open a private security advisory if the repository host supports it. If not,
contact the maintainers through the repository owner profile.

Please include:

- Affected version or commit.
- Reproduction steps.
- Expected and actual behavior.
- Whether local files, credentials, agent transcripts, or Remote UI access are
  exposed.

## Remote UI

Keep unauthenticated access on loopback. For remote access, use a private
token file and an HTTPS proxy. Follow the [host setup](README.md#start-from-source).

Public screenshots should redact MagicDNS URLs, Tailscale IPs, QR codes, local
paths, project names, PR URLs, and agent transcripts.

## Secrets And Logs

Do not commit:

- `.env`
- The state directory, token files and logs
- `tmp/`
- Agent raw logs, memory files, status files, or attachments
- Provider account IDs or model profile ARNs
