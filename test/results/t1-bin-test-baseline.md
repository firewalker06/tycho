# T1 full test baseline

- Revision: `4d85ec0932c93baa87bb301256ecda4d8084cdd7` (instrumentation worktree dirty during this baseline).
- Result: exit 0; 151 test files and 3 checks passed.
- Full-run wall time: 566.16 s.
- Full-run monotonic elapsed time: 566.16 s.
- Ruby 4.0.9 on arm64-darwin25; one serial worker; TUI disabled.
- Test commands use a fresh temporary HOME, Tycho home, skills home, and logs root. Bundler activation and Ruby startup are included in each command timing.
- Warm dependency setup: `bundle install` took 0.222 s (exit 0). The initial install reported one gem installed but had no captured timer; this repeat is not an install-time measurement.
- This first run emitted JSON encoding warnings for command paths. The instrumentation now normalizes those paths; the final exact-SHA run will verify the fix.
- First-run failures: none.

## Top 10 test-file costs

| Rank | Test file | Wall (s) | Monotonic (s) | Exit |
|---:|---|---:|---:|---:|
| 1 | `test/remote_ui_queue_result_service_test.rb` | 182.09 | 182.09 | 0 |
| 2 | `test/cli_command_test.rb` | 83.22 | 83.22 | 0 |
| 3 | `test/remote_server_test.rb` | 64.22 | 64.22 | 0 |
| 4 | `test/delegation_runner_test.rb` | 39.02 | 39.02 | 0 |
| 5 | `test/prompt_queue_test.rb` | 23.86 | 23.86 | 0 |
| 6 | `test/custom_prompt_transport_test.rb` | 21.23 | 21.23 | 0 |
| 7 | `test/pi_rpc_transport_test.rb` | 18.24 | 18.24 | 0 |
| 8 | `test/managed_agent_test.rb` | 11.80 | 11.80 | 0 |
| 9 | `test/agent_focus_test.rb` | 8.71 | 8.71 | 0 |
| 10 | `test/agent_prompt_transport_test.rb` | 7.54 | 7.54 | 0 |

See `t1-bin-test-baseline.jsonl` for all command records and `t1-bin-test-baseline.log` for full output.
