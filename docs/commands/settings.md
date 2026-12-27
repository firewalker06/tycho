# Export local settings

Set `TYCHO_STATE_DIR` to the local state directory. Run this command to save the JSON document.

```sh
bin/tycho-next settings export --json > settings.json
```

The command reads the local database without starting the host or running a harness.
It writes to standard output. An empty state directory gives empty lists.
The command returns status 64 for invalid arguments and status 1 if it cannot read the settings.

## Output fields

`schema_version` is 1. The `settings` object contains these fields.

| Field | Contents |
| --- | --- |
| `projects` | Project key, name, path, group, agent, model, reasoning effort and effective visibility in `hidden` |
| `default_project_key` | Saved Quick Agent default, when set |
| `loop_settings` | Saved interval in minutes and local end time, when set |
| `peers` | Server key, base URL, name and icon |
| `custom_harnesses` | Harness key, adapter and configured prompt transport |
| `harness_catalogs` | Harness key, model IDs and reasoning efforts |

Optional fields appear when available. The export excludes token values, private keys,
push subscriptions, cached data, commands, hooks, prompts, agent history and scheduled jobs.

## Set up another host

Use the exported settings as a reference. Check the project paths and configure the
harness commands on the destination host. Use the sorted, unique names in
`required_credentials` to check which values you must supply.

- For a peer that uses `token_env`, set the exact variable name in the host environment.
  Preserve case and punctuation, including hyphens in names such as `OFFICE-TOKEN`.
- For `peer:KEY`, register the peer and run `tycho-next server login KEY < ./peer-token`
  with the new token in a private file.
- For a custom harness, check each name from its leading `env` assignments.
  Set local process options such as `PATH` and obtain new credentials for secret variables.

See [Connected server credentials](../CLI.md#connected-server-credentials) for peer setup.
