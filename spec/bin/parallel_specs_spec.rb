# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

# bin/parallel_specs, run from a temp copy with a fake `bundle` first on the PATH, so no database is made and no
# suite runs inside the suite. TMPDIR is the temp folder too: the lock of a real run (this one) is never touched.
RSpec.describe "bin/parallel_specs" do
  root = File.expand_path("../..", __dir__)

  # Logs each call with its database; an rspec call writes the JSON report rspec would (one example a file).
  fake_bundle = <<~'RUBY'
    #!/usr/bin/env ruby
    require "json"
    command = ARGV.drop(1)
    File.open(ENV.fetch("CALLS"), "a") { |file| file.puts([ ENV["RAILS_ENV"], ENV["DATABASE_URL"], *command ].join(" ")) }
    exit(1) if command.include?("db:create") && ENV["NO_DATABASE"]
    exit(0) unless command.first == "rspec"

    files = command.grep(/_spec\.rb\z/)
    abort "stopped early" if files.any? { |file| file.include?("crash") }
    failed = files.grep(/broken/)
    failed.each { |file| puts "rspec ./#{file}:3 # Synth fails" }
    examples = files.map { |file| { file_path: "./#{file}", run_time: file.include?("slow") ? 30.0 : 0.5 } }
    summary = { example_count: files.size, failure_count: failed.size, pending_count: 0, errors_outside_of_examples_count: 0, duration: 1.5 }
    File.write(command[command.index("--out") + 1], JSON.generate(examples: examples, summary: summary))
    exit(failed.empty?)
  RUBY

  around do |example|
    Dir.mktmpdir("parallel_specs") do |dir|
      @dir = dir
      %w[bin fake spec/models].each { |folder| FileUtils.mkdir_p(File.join(dir, folder)) }
      FileUtils.cp(File.join(root, "bin/parallel_specs"), File.join(dir, "bin"))
      File.write(File.join(dir, "fake/bundle"), fake_bundle)
      FileUtils.chmod(0o755, File.join(dir, "fake/bundle"))
      example.run
    end
  end

  def add_specs(*names) = names.each { |name| File.write(File.join(@dir, "spec/models/#{name}_spec.rb"), "# synthetic\n") }

  def run_script(*args, env: {})
    env = { "PATH" => "#{@dir}/fake:#{ENV.fetch('PATH')}", "TMPDIR" => @dir, "CALLS" => "#{@dir}/calls", "DATABASE_URL" => nil }.merge(env)
    Bundler.with_unbundled_env { Open3.capture2e(env, "ruby", "#{@dir}/bin/parallel_specs", *args) }
  end

  def calls = File.exist?("#{@dir}/calls") ? File.readlines("#{@dir}/calls", chomp: true) : []

  def listed(out) = out.split(/^part \d+: .*\n/).drop(1).map { |files| files.lines.map(&:strip) }

  it "puts every spec file of this repository in exactly one part, the import specs in the same one" do
    out, status = Bundler.with_unbundled_env { Open3.capture2e("ruby", "#{root}/bin/parallel_specs", "--list", "--parts", "4") }
    parts = listed(out)

    expect(status).to be_success
    expect(parts.size).to eq(4)
    expect(parts.flatten).to match_array(Dir.glob("spec/**/*_spec.rb", base: root))
    expect(parts.count { |files| files.grep(/import/).any? }).to eq(1)
  end

  it "runs each part on its own database, adds the counts up, drops the databases and exits 0" do
    add_specs("synth_a", "synth_b", "synth_c")

    out, status = run_script("--parts", "2")

    expect(status).to be_success
    expect(out).to match(/^Total: 3 examples, 0 failures, 0 pending in \d+ s$/)
    urls = %w[mysql2:///graph_mem_test_p1 mysql2:///graph_mem_test_p2]
    expect(calls.first(2)).to match_array(urls.map { |url| "test #{url} rails db:create db:schema:load" })
    expect(calls.grep(/ rspec /).map { |call| call.split[1] }).to match_array(urls)
    expect(calls.last(2)).to match_array(urls.map { |url| "test #{url} rails db:drop" })
  end

  it "exits 1 when a part fails, printing the line that runs the example again" do
    add_specs("synth_a", "synth_broken")

    out, status = run_script("--parts", "2")

    expect(status.exitstatus).to eq(1)
    expect(out).to include("rspec ./spec/models/synth_broken_spec.rb:3 # Synth fails").and(match(/^part \d: FAILED, 1 examples, 1 failures/))
    expect(calls.grep(/db:drop/).size).to eq(2)
  end

  it "exits 1 when a part stops before its summary" do
    add_specs("synth_a", "synth_crash")

    out, status = run_script("--parts", "2")

    expect(status.exitstatus).to eq(1)
    expect(out).to match(/^part \d: FAILED, no result \(it stopped early\)$/)
  end

  it "runs no spec when a database can't be prepared" do
    add_specs("synth_a")

    out, status = run_script(env: { "NO_DATABASE" => "1" })

    expect(status.exitstatus).to eq(1)
    expect(out).to include("A test database could not be prepared")
    expect(calls.grep(/ rspec /)).to be_empty
  end

  it "keeps the host and user of a DATABASE_URL the caller set, never its database" do
    add_specs("synth_a")

    run_script(env: { "DATABASE_URL" => "mysql2://synth@127.0.0.1:3399/synth_production" })

    expect(calls.map { |call| call.split[1] }.uniq).to eq([ "mysql2://synth@127.0.0.1:3399/graph_mem_test_p1" ])
  end

  it "balances the next run by the times of the last one" do
    add_specs("synth_a", "synth_b", "synth_c", "synth_slow")
    run_script("--parts", "2")

    expect(listed(run_script("--parts", "2", "--list").first)).to include([ "spec/models/synth_slow_spec.rb" ])
  end
end
