# Minitest for Crystal

Unit tests and assertions for the Crystal programming language, using the
fantastic [minitest](https://github.com/seattlerb/minitest) as reference.

The minitest rationale brings a number of benefits over stdlib `spec`:

- Test suites (and `describe` blocks) are simple classes. Build a test suite
  hierarchy, add methods and include modules without polluting the global
  namespace, and don't impact other test suites.
- One module per suite, not everything in a single module (faster codegen).
- Simple assertions and `expect` expectations.

Increase the trust in your program's correctness:

- Test suites run **concurrently** to each others with `--parallel N` (this
  fork keeps one worker by default; see below).
- Tests run in **random** order by default — use seed for reproducible runs.
- **Chaos mode** to flatten tests and randomize everything (full random, full
  concurrent, full parallel).

## Getting Started

Given that you'd like to test the following class:

```crystal
class Meme
  def i_can_has_cheezburger?
    "OHAI!"
  end

  def will_it_blend?
    "YES!"
  end
end
```

### Unit Tests

Define your tests as methods beginning with `test_`:

```crystal
require "minitest/autorun"

class MemeTest < Minitest::Test
  def meme
    @meme ||= Meme.new
  end

  def test_that_kitty_can_eat
    assert_equal "OHAI!", meme.i_can_has_cheezburger?
  end

  def test_that_it_will_not_blend?
    refute_match /^no/i, meme.will_it_blend?
  end

  def test_that_will_be_skipped
    skip "test this later"
  end
end
```

### Specs

Specs follow the same
[design rationale](https://github.com/seattlerb/minitest/blob/master/design_rationale.rb)
as the original Minitest: `describe` generates classes that inherit from
Minitest::Spec, and `it` generates test methods.

```crystal
require "minitest/autorun"

describe Meme do
  let(:meme) { Meme.new }

  describe "when asked about cheeseburgers" do
    it "must respond positively" do
      expect(meme.i_can_has_cheezburger?).must_equal("OHAI!")
    end
  end

  describe "when asked about blending possibilities" do
    it "won't say no" do
      expect(meme.will_it_blend?).wont_match(/^no/i)
    end
  end
end
```

You may use assertions in your specs (they're the same). Unlike upstream, this
fork still adds the expectations to every object, so the short form works too
(build with `-Dmt_no_expectations` to leave `Object` alone):

```crystal
meme.i_can_haz_cheezeburger?.must_equal("OHAI!")
meme.will_it_blend?.wont_match(/^no/i)
```

### Run Tests

Eventually run the tests:

```
$ crystal run test/meme_test.cr spec/meme_spec.cr -- --verbose
```

You may filter your tests using an exact test name, or a regexp. The
describe's title and `Class#test_name` match too, so a title with punctuation
in it does not have to be turned into a method name by hand:

```
$ crystal run test/meme_test.cr -- -n test_that_kitty_can_eat
$ crystal run test/meme_test.cr -- -n /will/
$ crystal run test/meme_test.cr -- -n "/when asked about blending/"
```

Run the single test declared at a line, the way a failing stack trace points at
it (spec-style `it` declarations only; a plain `def test_*` has no declaration):

```
$ crystal run spec/meme_spec.cr -- --line 17
$ crystal run spec/meme_spec.cr -- --location spec/meme_spec.cr:17
```

`crystal spec` parses `--location` itself, so under `crystal spec file -- ...`
only `--line` reaches minitest; `--location` works when a built test binary is
run directly.

Stop at the first failure instead of running the rest:

```
$ crystal run spec/meme_spec.cr -- --fail-fast
```

Tag tests and select them at run time. `--tag` is repeatable; a tag prefixed
with `~` is excluded, any other is required:

```crystal
describe Meme do
  it "starts a server", tags: :slow do
  end

  it "starts a server too", tags: [:slow, :infra] do
  end
end
```

```
$ crystal run spec/meme_spec.cr -- --tag slow
$ crystal run spec/meme_spec.cr -- --tag slow --tag ~infra
```

`before_all` and `after_all` run once per describe, with its first and last
test, instead of before and after every test like `before`/`after`. They run on
that test's instance, so state shared with the tests has to be class level:

```crystal
describe Meme do
  before_all { @@server = start_server }
  after_all { @@server.stop }

  it "talks to the server" do
  end
end
```

Every `it` needs a name, and two names that turn into the same method are a
compile error (either would otherwise silently replace a sibling test). Several
`before`/`after` (or `before_each`/`after_each`) blocks in one describe all run,
in order, after the parent describe's.

`assert_raises_message(Klass, "substring")` or `assert_raises_message(Klass, /regex/)`
also checks the exception's message.

#### Concurrency scopes for `--parallel`

The fork runs one worker fiber unless `--parallel N` says otherwise (upstream
defaults to one per CPU). Worker fibers share the default execution context,
sized by `CRYSTAL_WORKERS` (OS threads) independently of `--parallel`, so a suite
can run many worker fibers on one thread.

Under `--parallel N`, a describe whose tests touch process-wide state declares it:

```crystal
describe "reading HOME" do
  serial!     # one serial test at a time; parallel tests keep running
end

describe "a fake PATH" do
  exclusive!  # runs with nothing else in flight
end
```

Nested describes inherit the scope. Serial tests hold the reentrant
`Minitest::Gate::STATE_MUTEX`, which helpers that swap global state can take too.
Exclusive suites are scheduled before everything else, so they run back to back
instead of each waiting for the parallel tests in flight to drain.

#### Sharding, timings and stall reports

One built test binary can be split over several processes per test:

```
$ MINITEST_SLICE_MAP=map.tsv MINITEST_SLICE_INDEX=0 MINITEST_SLICE_COUNT=4 ./test_binary
```

The map lists `Class#test_name<TAB>shard` rows (from your own balancer); a test it
does not list is hashed onto exactly one shard. `shard_together!` keeps a whole
describe on one shard, for tests sharing one expensive memoized fixture. Tests
another shard owns are not collected, so they do not show in the summary.

`MINITEST_TIMINGS=file` appends `seconds<TAB>serial|parallel<TAB>Class#test<TAB>run id`
per test (the wait for a scope's lock is not counted; `MINITEST_RUN_ID` sets the
run id). `MINITEST_WEIGHTS=file` reads `seconds<TAB>Class#test` rows back
(extra columns ignored) and starts the heaviest describes first, so a long one is
not picked up last and left running alone; unlisted tests weigh the mean.
`--stall-seconds N` (or `MINITEST_STALL_SECONDS`) names every test still
running after N seconds on STDERR, with the scope locks' holders.

When using Minitest::Spec with assertions or the `expect` syntax, you can avoid to taint Object with all the `#must_` and `#wont_` expectations:

```
$ crystal run -Dmt_no_expectations spec/meme_spec.cr
```

## License

Distributed under the MIT License. Please see
[LICENSE](https://github.com/ysbaddaden/minitest.cr/tree/master/LICENSE) for details.

## Credits

- Julien Portalier @ysbaddaden for the Crystal implementation
- Ryan Davis @zenspider and seattle.rb for the original Ruby gem
