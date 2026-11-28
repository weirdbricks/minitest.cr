require "../src/autorun"

# In-process checks: this suite itself runs with --parallel, so the scopes are
# exercised against real concurrent tests.

describe "exclusive scope" do
  exclusive!

  it "runs with no parallel test in flight" do
    3.times do
      assert_equal 0, Minitest::Gate.active_parallel
      sleep 2.milliseconds
    end
  end

  it "holds the state lock too" do
    assert_equal "exclusive scope#test_holds_the_state_lock_too", Minitest::Gate.state_holder
    assert_equal "exclusive scope#test_holds_the_state_lock_too", Minitest::Gate.excl_holder
  end

  describe "nested" do
    it "inherits the scope" do
      assert_equal 0, Minitest::Gate.active_parallel
      assert_equal "exclusive scope::nested#test_inherits_the_scope", Minitest::Gate.excl_holder
    end
  end
end

describe "serial scope" do
  serial!

  it "holds the state lock" do
    assert_equal "serial scope#test_holds_the_state_lock", Minitest::Gate.state_holder
  end
end

describe "chained before blocks" do
  @log = [] of String

  before { @log << "first" }
  before { @log << "second" }
  before_each { @log << "third" }

  it "runs every block in declaration order" do
    assert_equal ["first", "second", "third"], @log
  end

  describe "nested" do
    before { @log << "child" }

    it "runs the parent's blocks before its own" do
      assert_equal ["first", "second", "third", "child"], @log
    end
  end
end

describe "assert_raises_message" do
  it "checks a substring of the message" do
    ex = assert_raises_message(ArgumentError, "bad") { raise ArgumentError.new("a bad value") }
    assert_equal "a bad value", ex.message
  end

  it "checks a regex against the message" do
    assert_raises_message(ArgumentError, /\Aa \w+ value\z/) { raise ArgumentError.new("a bad value") }
  end

  it "fails on a different message" do
    assert_raises(Minitest::Assertion) do
      assert_raises_message(ArgumentError, "good") { raise ArgumentError.new("a bad value") }
    end
  end
end

describe "Minitest::Slice" do
  it "gives a measured test to the shard the balancer assigned it to" do
    slice = Minitest::Slice.new(1, 4, Set{"Spec#mine"}, Set{"Spec#mine", "Spec#theirs"})
    assert slice.runs?("Spec#mine")
    refute slice.runs?("Spec#theirs")
  end

  it "loads a map file, claiming only this shard's rows" do
    path = File.tempname("slice-map", ".tsv")
    File.write(path, "Spec#zero\t0\nSpec#one\t1\nSpec#two\t1\n")
    slice = Minitest::Slice.load(path, 1, 3) || raise "expected a slice for shard 1 of 3"
    refute slice.runs?("Spec#zero")
    assert slice.runs?("Spec#one")
    assert slice.runs?("Spec#two")
    assert_equal Minitest::Slice.slot("Spec#new", 3) == 1, slice.runs?("Spec#new")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "scatters an unmeasured test onto exactly one shard" do
    slices = (0...4).map { |index| Minitest::Slice.new(index, 4, Set(String).new, Set(String).new) }
    500.times do |index|
      assert_equal 1, slices.count(&.runs?("Spec#unmeasured #{index}"))
    end
  end

  it "keeps a group on the shard of its first measured test" do
    slice = Minitest::Slice.new(2, 4, Set{"G#b"}, Set{"G#a", "G#b"}, {"G#a" => 3, "G#b" => 2})
    refute slice.runs?("G#b", "G")
    other = Minitest::Slice.new(3, 4, Set{"G#a"}, Set{"G#a", "G#b"}, {"G#a" => 3, "G#b" => 2})
    assert other.runs?("G#b", "G")
  end

  it "refuses an index outside the shard range" do
    path = File.tempname("slice-map", ".tsv")
    File.write(path, "Spec#zero\t0\n")
    assert_nil Minitest::Slice.load(path, 4, 4)
    assert_nil Minitest::Slice.load(path, 0, 0)
  ensure
    File.delete(path) if path && File.exists?(path)
  end
end

# End to end: slicing, shard_together!, timings and exclusive-first ordering in
# a separately built binary, driven through the environment like a sharded run.
class SchedulingRunTest < Minitest::Test
  HEX         = Random::Secure.hex(3)
  BINARY_PATH = File.expand_path("scheduling_#{HEX}_test", __DIR__)
  SOURCE_PATH = BINARY_PATH + ".cr"

  FIXTURE = <<-CR
    require "../src/autorun"

    def mark(name)
      File.open(ENV["MARKER"], "a") { |file| file.puts name }
    end

    describe "Plain" do
      it "p1" { mark("p1") }
      it "p2" { mark("p2") }
      it "p3" { mark("p3") }
      it "p4" { mark("p4") }
    end

    describe "Together" do
      shard_together!
      it "t1" { mark("t1") }
      it "t2" { mark("t2") }
      it "t3" { mark("t3") }
    end

    describe "Exclusive" do
      exclusive!
      it "x1" { mark("x1") }
    end
    CR

  {% if flag?(:interpreted) %}
    def setup
      skip "Process doesn't work in the Crystal interpreter"
    end
  {% else %}
    begin
      File.write(SOURCE_PATH, FIXTURE)
      unless Process.run(ENV.fetch("CRYSTAL", "crystal"), ["build", SOURCE_PATH, "-o", BINARY_PATH]).success?
        STDERR.puts "Failed to build scheduling test"
        Minitest.exit(1)
      end
    end

    Minitest.after_run do
      [BINARY_PATH, SOURCE_PATH].each { |path| File.delete(path) if File.exists?(path) }
    end
  {% end %}

  private def run_binary(env : Hash(String, String), args = [] of String) : {Array(String), String}
    marker = File.tempname("scheduling-marks")
    stdout = IO::Memory.new
    Process.run(BINARY_PATH, args, env: env.merge({"MARKER" => marker}), output: stdout, error: Process::Redirect::Close)
    marks = File.exists?(marker) ? File.read_lines(marker) : [] of String
    {marks, stdout.to_s}
  ensure
    File.delete(marker) if marker && File.exists?(marker)
  end

  def test_slices_split_the_tests_and_keep_a_group_together
    map = File.tempname("slice-map", ".tsv")
    File.write(map, "Plain#test_p1\t0\nPlain#test_p2\t1\n")
    all = [] of String
    3.times do |index|
      marks, stdout = run_binary({"MINITEST_SLICE_MAP" => map, "MINITEST_SLICE_INDEX" => index.to_s, "MINITEST_SLICE_COUNT" => "3"})
      assert_match "#{marks.size} tests, 0 failures", stdout
      assert marks.includes?("p1") if index == 0
      assert marks.includes?("p2") if index == 1
      together = marks.count(&.starts_with?("t"))
      assert together == 0 || together == 3, "shard #{index} ran #{together} of the 3 grouped tests"
      all.concat(marks)
    end
    assert_equal %w[p1 p2 p3 p4 t1 t2 t3 x1], all.sort
  ensure
    File.delete(map) if map && File.exists?(map)
  end

  def test_records_timings_with_the_scope
    timings = File.tempname("timings", ".tsv")
    run_binary({"MINITEST_TIMINGS" => timings, "MINITEST_RUN_ID" => "run-7"})
    rows = File.read_lines(timings).map(&.split('\t'))
    assert_equal 8, rows.size
    assert rows.all? { |row| row.size == 4 && row[3] == "run-7" && row[0].to_f? }
    assert_equal ["serial"], rows.select { |row| row[2] == "Exclusive#test_x1" }.map(&.[1])
    assert_equal ["parallel"], rows.select { |row| row[2] == "Plain#test_p1" }.map(&.[1])
  ensure
    File.delete(timings) if timings && File.exists?(timings)
  end

  def test_orders_batches_heaviest_first_with_weights
    weights = File.tempname("weights", ".tsv")
    File.write(weights, "# seconds\ttest\n9.5\tTogether#test_t1\t0\n0.01\tPlain#test_p1\n0.01\tPlain#test_p2\n")
    5.times do |seed|
      marks, _ = run_binary({"SEED" => seed.to_s, "MINITEST_WEIGHTS" => weights})
      assert_equal "x1", marks.first?, "seed #{seed}: #{marks}"
      assert_equal %w[t1 t2 t3], marks[1, 3].sort, "seed #{seed}: #{marks}"
    end
  ensure
    File.delete(weights) if weights && File.exists?(weights)
  end

  def test_runs_exclusive_suites_first
    5.times do |seed|
      marks, _ = run_binary({"SEED" => seed.to_s})
      assert_equal "x1", marks.first?, "seed #{seed}: #{marks}"
    end
  end
end
