require "set"

module Minitest
  # Concurrency scopes for --parallel runs. Every test is one of:
  #
  # - parallel (the default): any number run at once.
  # - serial (`serial!` in a describe): serial tests run one at a time, holding
  #   `Gate::STATE_MUTEX` across before_all, setup, body, teardown and after_all.
  #   Parallel tests keep running beside them, so serial is for state only other
  #   serial tests read (ENV that a concurrent parallel test never looks at).
  # - exclusive (`exclusive!`): runs with the whole process quiesced; every
  #   in-flight test finishes first and none starts until it is done. For state
  #   any test may read (PATH, HOME, a process-wide memo).
  #
  # The scope is declared per describe and inherited by nested describes, which
  # are subclasses. Code outside the tests that touches the same state (helpers
  # that swap ENV) can take `Gate::STATE_MUTEX` themselves: it is reentrant.
  #
  # Exclusive suites are scheduled before every other batch (see
  # Minitest.build_batches), so they run back to back on an idle process instead
  # of each one waiting for the parallel tests in flight to drain.
  module Gate
    # One lock for all process-global mutable state. Reentrant, so a serial test
    # can call a helper that takes it again.
    STATE_MUTEX = Mutex.new(:reentrant)

    # A readers-writer lock over the test fibers: parallel tests are readers,
    # exclusive tests the writer. EXCL_MUTEX is held across the whole exclusive
    # window (not borrowed to flip a flag), so the next exclusive test cannot
    # start until the previous one has released it, and enter_parallel /
    # exit_parallel block on the same lock. Lock order: EXCL_MUTEX, then
    # STATE_MUTEX.
    #
    # Writer preference: while an exclusive test waits, no new parallel test may
    # start. Without it a worker fiber that finishes a parallel test starts the
    # next one without yielding, the active count is almost never 0 at a poll,
    # and exclusive tests starve.
    EXCL_MUTEX = Mutex.new
    @@active_parallel = 0
    @@exclusive_waiting = 0

    # Which test holds each lock, for stall reports.
    class_property excl_holder : String? = nil
    class_property state_holder : String? = nil

    def self.active_parallel : Int32
      @@active_parallel
    end

    def self.exclusive_waiting : Int32
      @@exclusive_waiting
    end

    # Runs the block in the given scope and yields the scope name ("serial" for
    # serial and exclusive, "parallel" otherwise) once the locks are held, so
    # the time spent waiting for them can be left out of a measurement.
    def self.run(test : String, exclusive : Bool, serial : Bool, & : String ->) : Nil
      if exclusive
        enter_exclusive
        @@excl_holder = test
        begin
          hold_state(test) { yield "serial" }
        ensure
          @@excl_holder = nil
          exit_exclusive
        end
      elsif serial
        hold_state(test) { yield "serial" }
      else
        enter_parallel
        begin
          yield "parallel"
        ensure
          exit_parallel
        end
      end
    end

    private def self.hold_state(test : String, &) : Nil
      STATE_MUTEX.synchronize do
        @@state_holder = test
        yield
      ensure
        @@state_holder = nil
      end
    end

    # Returns with EXCL_MUTEX held; exit_exclusive releases it.
    def self.enter_exclusive : Nil
      EXCL_MUTEX.synchronize { @@exclusive_waiting += 1 }
      loop do
        EXCL_MUTEX.lock
        if @@active_parallel == 0
          @@exclusive_waiting -= 1
          return
        end
        EXCL_MUTEX.unlock
        sleep 1.millisecond
      end
    end

    def self.exit_exclusive : Nil
      EXCL_MUTEX.unlock
    end

    def self.enter_parallel : Nil
      loop do
        EXCL_MUTEX.lock
        if @@exclusive_waiting == 0
          @@active_parallel += 1
          EXCL_MUTEX.unlock
          return
        end
        EXCL_MUTEX.unlock
        sleep 1.millisecond
      end
    end

    def self.exit_parallel : Nil
      EXCL_MUTEX.lock
      @@active_parallel -= 1
      EXCL_MUTEX.unlock
    end
  end

  # Names every test that has been running longer than
  # `Minitest.options.stall_seconds` (MINITEST_STALL_SECONDS; 0, the default,
  # turns it off) on STDERR, once per test, with the gate's lock holders and
  # every test in flight. A fiber cannot be killed from outside, so this only
  # reports; whatever runs the binary bounds it. A test waiting for the gate
  # counts as in flight: the oldest test is often a victim queued behind the
  # real holder, and the lock line names that one.
  module Watchdog
    @@mutex = Mutex.new
    @@in_flight = {} of Fiber => {String, Time::Instant}
    @@reported = Set(String).new
    @@started = false

    def self.track(test : String, &) : Nil
      @@mutex.synchronize do
        @@in_flight[Fiber.current] = {test, Time.instant}
        unless @@started || Minitest.options.stall_seconds <= 0
          @@started = true
          spawn { watch }
        end
      end
      yield
    ensure
      @@mutex.synchronize { @@in_flight.delete(Fiber.current) }
    end

    private def self.watch : Nil
      loop do
        sleep 5.seconds
        limit = Minitest.options.stall_seconds
        next if limit <= 0
        now = Time.instant
        stalled = [] of {String, Int32, Int32}
        @@mutex.synchronize do
          @@in_flight.each_value do |(test, started)|
            elapsed = (now - started).total_seconds
            next if elapsed < limit
            next unless @@reported.add?(test)
            stalled << {test, elapsed.to_i, @@in_flight.size}
          end
        end
        next if stalled.empty?
        stalled.each do |(test, elapsed, count)|
          STDERR.puts "test: still running after #{elapsed}s with #{count} test(s) in flight: #{test}"
        end
        report_locks(now)
      end
    end

    private def self.report_locks(now : Time::Instant) : Nil
      lines = @@mutex.synchronize do
        @@in_flight.values.map { |(test, started)| "test:   #{(now - started).total_seconds.to_i}s #{test}" }
      end
      STDERR.puts "test: locks: active_parallel=#{Gate.active_parallel} exclusive_waiting=#{Gate.exclusive_waiting} " \
                  "EXCL_MUTEX held by #{Gate.excl_holder || "-"}; STATE_MUTEX (test-level) held by #{Gate.state_holder || "-"}; in flight:"
      lines.each { |line| STDERR.puts line }
    end
  end

  # MINITEST_TIMINGS=<file> appends "<seconds>\t<serial|parallel>\t<Class#test>\t<run id>"
  # for every test as it finishes (appended as it goes, not at exit). The time
  # starts once the gate's locks are held, so waiting for them is not counted.
  # MINITEST_RUN_ID groups the records of the shard processes of one run; it
  # defaults to "<unix time>-<pid>".
  module Timings
    MUTEX  = Mutex.new
    PATH   = ENV["MINITEST_TIMINGS"]?.presence
    RUN_ID = ENV["MINITEST_RUN_ID"]? || "#{Time.utc.to_unix}-#{Process.pid}"

    def self.record(test : String, scope : String, elapsed : Time::Span) : Nil
      return unless path = PATH
      MUTEX.synchronize do
        File.open(path, "a") { |file| file.puts "#{elapsed.total_seconds.round(2)}\t#{scope}\t#{test}\t#{RUN_ID}" }
      end
    end
  end

  # MINITEST_WEIGHTS=<file> of "<seconds>\t<Class#test>" rows (the format
  # MINITEST_TIMINGS-derived weight baselines use; extra columns are ignored)
  # orders the batches heaviest first. A batch weighs the sum of its tests; a
  # test the file does not know weighs the mean of the known ones, so a new slow
  # test is neither dropped to the back nor pushed to the front.
  module Weights
    def self.load(path : String) : Hash(String, Float64)
      weights = {} of String => Float64
      File.each_line(path) do |line|
        next if line.starts_with?('#')
        seconds, _, name = line.rstrip.partition('\t')
        name = name.partition('\t')[0]
        next if name.empty?
        if value = seconds.to_f?
          weights[name] = value
        end
      end
      weights
    end

    def self.from_env : Hash(String, Float64)?
      return nil unless path = ENV["MINITEST_WEIGHTS"]?.presence
      load(path)
    rescue ex : File::Error
      STDERR.puts "minitest: ignoring unusable weights (#{path}): #{ex.message}"
      nil
    end

    def self.heaviest_first(batches : Array(Array(Runnable::Data)),
                            weights : Hash(String, Float64)? = from_env) : Array(Array(Runnable::Data))
      return batches if weights.nil? || weights.empty?
      unknown = weights.sum(&.[1]) / weights.size
      keyed = batches.map_with_index do |batch, index|
        weight = batch.sum { |(suite, name, _proc, _location)| weights["#{suite.name}##{name}"]? || unknown }
        {-weight, index, batch}
      end
      keyed.sort_by! { |(weight, index, _batch)| {weight, index} }.map(&.[2])
    end
  end

  # Per-test slicing for sharding one suite binary over several processes.
  # MINITEST_SLICE_MAP names a file of "<Class#test_name>\t<shard index>" rows
  # (e.g. from a balancer over measured timings); MINITEST_SLICE_INDEX and
  # MINITEST_SLICE_COUNT identify this process. A test the map does not know is
  # FNV-hashed onto a shard, so every shard agrees and nothing is dropped. A
  # describe that calls `shard_together!` stays whole on one shard: the map's
  # shard of its lexicographically first measured test, else a hash of the
  # describe's name.
  #
  # Slicing happens when tests are collected, like --name, so tests owned by
  # another shard are not counted, do not trip before_all/after_all, and do not
  # appear in the summary.
  struct Slice
    getter index : Int32
    getter count : Int32

    def initialize(@index : Int32, @count : Int32, @owned : Set(String), @known : Set(String),
                   @shard_of : Hash(String, Int32) = {} of String => Int32)
      @group_slots = {} of String => Int32
    end

    # nil (run everything) for an index outside 0...count.
    def self.load(map_path : String, index : Int32, count : Int32) : Slice?
      return nil unless count > 0 && index >= 0 && index < count
      owned = Set(String).new
      known = Set(String).new
      shard_of = {} of String => Int32
      File.each_line(map_path) do |line|
        name, _, shard = line.rstrip.rpartition('\t')
        next if shard.empty? || name.empty?
        known << name
        shard_of[name] = shard.to_i
        owned << name if shard.to_i == index
      end
      Slice.new(index, count, owned, known, shard_of)
    end

    # The slice the environment hands this process, or nil.
    def self.from_env : Slice?
      map, index, count = ENV["MINITEST_SLICE_MAP"]?, ENV["MINITEST_SLICE_INDEX"]?, ENV["MINITEST_SLICE_COUNT"]?
      return nil unless map && index && count
      load(map, index.to_i, count.to_i)
    rescue ex : File::Error | ArgumentError
      STDERR.puts "minitest: ignoring unusable slice (#{map}): #{ex.message}"
      nil
    end

    def group_slot(group : String) : Int32
      @group_slots[group] ||= begin
        prefix = "#{group}#"
        first = @shard_of.keys.select(&.starts_with?(prefix)).min?
        first ? @shard_of[first] : Slice.slot(group, @count)
      end
    end

    # FNV-1a over the bytes: String#hash is seeded per process, so shards would
    # disagree about where an unmeasured test belongs.
    def self.slot(name : String, count : Int32) : Int32
      hash = 0xcbf29ce484222325_u64
      name.each_byte { |byte| hash = (hash ^ byte) &* 0x100000001b3_u64 }
      (hash % count).to_i
    end

    def runs?(name : String, group : String? = nil) : Bool
      return group_slot(group) == @index if group
      return @owned.includes?(name) if @known.includes?(name)
      Slice.slot(name, @count) == @index
    end
  end

  @@slice : Slice? = nil
  @@slice_loaded = false

  def self.slice : Slice?
    unless @@slice_loaded
      @@slice = Slice.from_env
      @@slice_loaded = true
    end
    @@slice
  end

  # For tests and runners that set the slice themselves.
  def self.slice=(slice : Slice?) : Nil
    @@slice = slice
    @@slice_loaded = true
  end
end
