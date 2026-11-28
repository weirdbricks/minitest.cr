# CHANGELOG

## v1.8.2 (weirdbricks fork)

`MINITEST_WEIGHTS=<file>` (`seconds<TAB>Class#test` rows, the shape a
`MINITEST_TIMINGS`-derived baseline has) orders the batches heaviest first after
the exclusive ones. Equal weights keep the seeded shuffle; tests inside a batch
stay shuffled; a test the file does not list weighs the mean of the listed ones.
Without the variable the order is unchanged. On a CPU-bound 6-shard suite this
removed a ~10s idle tail where one late long describe ran alone.

## v1.8.1 (weirdbricks fork)

Merged upstream main (8 commits: WaitGroup workers, simpler execution-context
setup, test fixes, README). Two upstream changes are overridden in the fork:
- `--parallel` still defaults to 1 worker (upstream: one per CPU).
- `Object` still includes the `must_*`/`wont_*` expectations unless built with
  `-Dmt_no_expectations` (upstream dropped it for `expect(...)`).

The option is now `Options#workers` (was `#fibers`). Worker fibers run on the
default execution context resized to `CRYSTAL_WORKERS`, not to `--parallel`.

## v1.8.0 (weirdbricks fork)

Breaking:
- An unnamed `it`, or two `it`s whose names map to the same method, is a compile
  error (each silently replaced a sibling test before).
- Several `before`/`after` blocks in one describe now all run (the last one used
  to replace the others).

Features:
- Concurrency scopes for `--parallel`: `serial!` and `exclusive!` per describe
  (`Minitest::Gate`); exclusive suites are scheduled first.
- Per-test sharding of one binary over processes: `MINITEST_SLICE_MAP` /
  `MINITEST_SLICE_INDEX` / `MINITEST_SLICE_COUNT`, plus `shard_together!`.
  Slicing happens at collection time, like `--name`.
- `MINITEST_TIMINGS` per-test timing records; `--stall-seconds` /
  `MINITEST_STALL_SECONDS` stall reports.
- `before_each` / `after_each`, and `assert_raises_message`.
- `Test#run_test`: override it to wrap a test inside its scope.

Fixes:
- `before_all` ran concurrently with the suite's other tests under `--chaos`;
  they now wait for it.
- After a `--fail-fast` stop, `after_all` ran for suites whose `before_all` never
  had.

## v1.7.0 (weirdbricks fork)

Features:
- `--fail-fast`: stop after the first failed test; the summary still prints and
  `after_all` still runs for a suite the stop cut short.
- `--line LINE` and `--location FILE:LINE`: run only the `it` declared there,
  matched against the declaration's whole `it .. end` range.
- Tags: `it "...", tags: :slow` (or an Array of Symbols/Strings) and `--tag TAG`,
  repeatable, with `~tag` excluding a tag.
- `before_all` / `after_all`: run once per describe, with its first/last test.
- `--name` also matches the describe's title and `Class#test_name`.
- `Runnable::Data` carries each test's declaration location.

## v1.6.2

Fixes:
- Support unicode in spec focus

## v1.6.1

Fixes:
- Resizes the default parallel exception context instead of starting a new
  context when using Crystal 1.18+ (didn't work in v1.6.0).

## v1.6.0

Features:
- Windows support by removing the POSIX `dup` calls with `IO#reopen`.
- Support for `--color` and `--no-color`.
- Resizes the default parallel exception context instead of starting a new
  context when using Crystal 1.18+.
- Added macOS, Windows and ARM targets on CI.

Fixes:
- Fixed the test suite on Windows.

## v1.5.0

Features:
- Add junit reporter (basic)

Fixes:
- `assert_same` fails to compile when using pointers

## v1.4.0

Features:
- start a MT context when execution contexts are enabled

Fixes:
- spec: support unicode in describe/it
- spec: fixes some namespacing issues (use camelcase instead of capitalize)

## v1.3.0

Features:
- Allow let with type declaration in specs.
- Added type signatures (mostly return types).
- Code refactoring to reduce some complexity.

Fixes:
- Infinite recursion with --help option
- Ameba warnings and crystal tool format.

## v1.2.3

Fixes:
- Special characters in spec `describe` and `it` names (e.g. `:`);
- Runner crashes when diff algorithm swapped expected and actual strings.

## v1.2.2

Fixes:
- Support for PCRE2
- Remove unused `@@mutex` from Minitest::Assertions
- Proper release (v1.2.0 was invalid with Shards)

## v1.1.0

Fixes:
- Compatibility with Crystal interpreter.
- Runnables aren't shuffled in non chaos mode.

Features:
- Add `message` helper to wrap custom messages for custom assertions on top of
  existing assertions (missing feature from original Ruby Minitest).
- Implements a diff algorithm to remove a dependency on `diff` external tools.

## v1.0.0

Identical to v0.5.1. A mere v1 stable release of Minitest for Crystal v1.

## v0.5.1

Requires:
- Crystal >= 0.34.0 (Errno changes)

## v0.5.0

Requires:
- Crystal >= 0.31.0 (Channel changes)

Fixes:
- MT compatibility

## v0.4.3

Fixes:
- compatibility with recent Crystal releases (Exception initializer hack);

## v0.4.2

Fixes:
- `--name` regression since `focus` was introduced.

## v0.4.1

Features:
- Introduce `minitest/focus` to specify tests/specs to focus. Complements the
  `--name` argument and is easier to use in specs.

Fixes:
- Local variable errors in `responds_to` assertions;
- Compatibility with Crystal 0.27.0

## v0.4.0

Features:
- Add `assert_instance_of`, `refute_instance_of` assertions;
- Add `must_be_instance_of`, `wont_be_instance_of` expectations;
- Add `capture_io`, `assert_silent`, `assert_output` assertions.
- Add `--chaos` to merge & shuffle all tests from all suites,
  instead of shuffling suites then shuffling tests for each suite;
- Add `--seed SEED` for reproducible test runs (can also be set
  with `SEED` environment variable).

## v0.3.6

Changes:
- Measure elapsed time using monotonic clock.

Fixes:
- Compatibility with Crystal 0.24.0

## v0.3.5

Changes:
- dropped artificial src/minitest namespace for files

Fixes:
- Compatibility with Crystal 0.19.0

## v0.3.4

Fixes:
- Compatibility with Crystal 0.17.0

## v0.3.3

Fixes:
- Compatibility with Crystal > 0.15.0

## v0.3.2

Fixes:
- Compatibility with Crystal 0.14.0

## v0.3.1

Fixes:
- Compatibility with Crystal 0.11.0

## v0.3.0

Breaking Change:
- Each test now runs in a single instance of the test class, so instance
  variables don't leak from one test to another.

  This change will have a breaking impact if you rely on instance variables to
  cache or share data between tests. You'll may want to use class variables for
  this purpose instead.

Fixes:
- Allow describes in specs to start with special chars like `.` or `#`
- Allow `skip :symbol` and `flunk :symbol`

## v0.2.0

Feature:
- `Minitest.after_run` hooks

Fixes:
- Crystal > 0.9.1 compatibility

## v0.1.5

Fixes:
- Don't exit until all test suites have completed
- Exception overload with Crystal 0.8.0

## v0.1.4

- Compatibility with Crystal 0.8.0

## v0.1.3

- Compatibility with Crystal 0.7.7 (no more `alias_method`)

## v0.1.2

- Fixes verbose mode

## v0.1.1

- Added shard.yml for shards dependency manager

## v0.1.0

- Initial release: unit tests, specs, runner, ...
