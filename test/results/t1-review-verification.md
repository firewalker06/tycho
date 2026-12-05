# T1 review fix verification

## Before the fix

A short runner probe used stub child commands. It did not run or claim to test the Tycho suite.

| Case | Expected runner status | Observed status |
|---|---:|---:|
| First child exits 37; timing file can be written | 37 | 37 |
| First child exits 37; timing path has a missing parent | 37 | 1 |
| First child exits 37; timing path is a directory | 37 | 1 |
| First child exits 37; timing path is a write-error device | 37 | 1 |

The write destination errors raised from the timing recorder. The `at_exit` write then replaced the child status with 1.

A second probe ran from a temporary directory. It set `GIT_DIR`, `GIT_WORK_TREE`, and `GIT_INDEX_FILE` to another temporary repository. The run record named that repository's revision `a0a3cc44371dc63f49a53bf4100385ec28319483` and marked it dirty. The script was in the Tycho checkout at revision `1a1536e68f2b19867c8f5862e6986c23e2586028`.

## After the fix

The same short runner probe used stub child commands. These results test runner exit handling only; they are not suite results.

| Case | Expected runner status | Observed status |
|---|---:|---:|
| Stub children pass; timing path has a missing parent | 0 | 0 |
| Test child exits 37; timing path has a missing parent | 37 | 37 |
| Test child exits 37; timing path is a directory | 37 | 37 |
| Stub children pass; timing path is a write-error device | 0 | 0 |

The existing `bin_test_environment_test.rb` now checks that timing output errors do not raise for a missing path, directory destination, denied open, partial write failure, or stderr write failure. It also checks Git metadata from another working directory with these overrides set: `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, `GIT_INDEX_FILE`, `GIT_CEILING_DIRECTORIES`, `GIT_DISCOVERY_ACROSS_FILESYSTEM`, and `GIT_CONFIG_COUNT` with its key and value entries. The recorded revision, worktree root, and dirty state must match the actual checkout.

The focused test passed. The full runner still selects sorted top-level `*_test.rb` files, skips the TUI test by default, and runs serially. The test-file list and command order are unchanged.

The first exact-head attempt stopped before suite execution because this note included absolute local device-path examples. The examples are now described without local paths.

## Timing evidence

The first complete baseline and its limits remain in `t1-bin-test-baseline.md`, `t1-bin-test-baseline.jsonl`, and `t1-bin-test-baseline.log`. That record names revision `4d85ec0932c93baa87bb301256ecda4d8084cdd7` and says its worktree was dirty during instrumentation. Do not infer a speed gain from the two full-run observations.
