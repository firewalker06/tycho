# Local state

Tycho Next creates `state.sqlite3` in the directory specified by
`TNEXT_STATE_DIR`. Use a new private directory for this alpha. Keep a separate
copy of an earlier alpha directory if you need its data.

CRuby loads the system SQLite library through Fiddle. On macOS, use the system
library. On Linux, install the system package that provides `libsqlite3.so.0`.
On Windows, make `sqlite3.dll` available to Ruby. For a source launch with a
different library location, set `TNEXT_SQLITE_LIBRARY` to its absolute path.
The Spinel build links the SQLite library through its FFI.

## Back up

1. Stop the scheduler from Settings. Let agent runs finish, then stop the
   host. Confirm that no agent worker or scheduler process still uses this
   state directory.
2. Copy `state.sqlite3` and its SQLite sidecar files, if present, as one
   set. Keep their original names. The database contains project settings,
   agent and schedule state, logs, and attachment references.
3. Copy `message-attachments/` for uploaded messages and
   `backdrop_images/` for uploaded background images. Copy `schedules/`
   for file-backed prompts. The database contains inquiry uploads and the
   default provider result schema. If you use `TNEXT_RESULT_SCHEMA_FILE`,
   back up that external schema separately.
4. Keep `remote-token` or a copy of your configured token file if you need
   the same remote access. Back up referenced workspace files and provider
   session directories separately. Restore those files to the same paths.

## Restore

1. Keep the host and its workers stopped. Create a private state directory.
2. Restore the database, its sidecar files, and the directories from the
   same backup. On Unix, use permissions `700` for the state directory and
   `600` for the database. Keep backup and restore copies private.
3. Restore the token and any separately backed up files. Start the host
   with the restored directory as `TNEXT_STATE_DIR`. Check a saved agent,
   its Focus and attachments, and the schedule list before starting the
   scheduler.

When a provider or worker stops unexpectedly, temporary output can remain
under `agent-runs/` or in a scheduler log file. Keep those files with a cold
backup if you need to restore an interrupted run before the host has
collected its output.

See [SQLite transactions](https://www.sqlite.org/lang_transaction.html) for
the commit and recovery behavior of the database.

## Full-text search prototype

`TnextConversationSearch` (`app/conversation_search.rb`) is an optional
prototype. It builds a local SQLite FTS5 index from the `conversation_pages`
table that the conversation index already fills (see `index_conversation` and
`conversation_page` above). The index lives in its own `conversation-search.sqlite3`
file next to `state.sqlite3`. It never reads or writes any other table, and it
never changes `state.sqlite3`'s schema or `SCHEMA_VERSION`, so a host can build
it, delete it, or skip it without any effect on the shipped conversation
index. Indexed text includes each block's message or summary content and its
attachment references' title, description, path, and URL, so a search match
can point back to a saved attachment without a separate metadata store.

```ruby
require_relative "app/conversation_search"
search = TnextConversationSearch.new(ENV.fetch("TNEXT_STATE_DIR"))
search.rebuild                      # Indexes every block already in conversation_pages.
search.search("budget report")      # Ranked matches with a highlighted snippet.
```

See `test/unit/conversation_search_test.rb` for a runnable demonstration.

Back up `conversation-search.sqlite3` with `state.sqlite3` using the same
steps as above if you keep it, or just rebuild it with `TnextConversationSearch#rebuild`
after a restore. It contains the same conversation content as `state.sqlite3`,
so treat it as just as private.

If Tycho Next moved full-text search onto `state.sqlite3` permanently, instead
of this sidecar prototype:

- The FTS5 virtual table would need its own entry in `TnextLocalState::SCHEMA`
  and its own `SCHEMA_VERSION`, so every host upgrades or rejects the new
  schema together with the rest of its state, the same way the conversation
  index was introduced.
- `index_conversation` would need to also update the FTS5 table in the same
  write transaction, instead of a separate `rebuild` pass, so search can never
  drift from the pages it indexes.
- Search would need its own revision check, the way `conversation_page`
  compares `version` and `digest`, so a stale read cannot mix pages from two
  different conversation snapshots.
- The backup and restore steps above would fold into the existing
  `state.sqlite3` steps, with no separate sidecar file to track.
