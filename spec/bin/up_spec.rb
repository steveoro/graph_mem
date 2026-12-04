# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "socket"
require "tmpdir"

# UI-2a A5: bin/up's LAN detection, run as `bin/up --print` from a temp copy with fake ip/route/
# ifconfig/ipconfig/hostname/scutil/uname binaries on a PATH that holds nothing else but a few
# standard tools. Synthetic addresses and names only; the real .env is never read.
RSpec.describe "bin/up" do
  script = File.expand_path("../../bin/up", __dir__)
  standard_tools = %w[bash sed awk grep tr head tail dirname cat sleep]

  linux = {
    "uname" => "echo Linux",
    "hostname" => "echo Synth-Box",
    "ip" => <<~SH
      case "$*" in
        "-4 route get 1.1.1.1") echo "1.1.1.1 via 10.9.8.1 dev eth0 src 10.9.8.18 uid 1000"; echo "    cache" ;;
        "-o -4 addr show dev eth0") echo "2: eth0    inet 10.9.8.18/24 brd 10.9.8.255 scope global dynamic eth0\\       valid_lft 86000sec" ;;
        *) exit 1 ;;
      esac
    SH
  }
  macos = {
    "uname" => "echo Darwin",
    "scutil" => '[ "$*" = "--get LocalHostName" ] && echo Synth-Mac',
    "route" => '[ "$*" = "-n get default" ] && printf "   route to: default\n    gateway: 172.20.0.1\n  interface: en0\n"',
    "ipconfig" => '[ "$*" = "getifaddr en0" ] && echo 172.20.1.5',
    "ifconfig" => "printf 'en0: flags=8863<UP> mtu 1500\\n\\tinet6 fe80::1%%en0 prefixlen 64\\n\\tinet 172.20.1.5 netmask 0xffff0000 broadcast 172.20.255.255\\n'"
  }

  around do |example|
    Dir.mktmpdir("bin_up") do |dir|
      @root = dir
      example.run
    end
  end

  def which(tool)
    ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, tool) }.find { |path| File.executable?(path) }
  end

  # Copies bin/up into the temp root and runs `bin/up --print` there with only +fakes+ and the
  # standard tools on PATH, and only +env+ in the environment.
  define_method(:run_up) do |fakes, env: {}, dotenv: nil, args: [ "--print" ], without: []|
    FileUtils.mkdir_p(File.join(@root, "bin"))
    FileUtils.cp(script, File.join(@root, "bin", "up"))
    File.write(File.join(@root, ".env"), dotenv) if dotenv
    path = File.join(@root, "path")
    FileUtils.mkdir_p(path)
    (standard_tools - without).each { |tool| File.symlink(which(tool), File.join(path, tool)) }
    fakes.each do |name, body|
      File.write(File.join(path, name), "#!/bin/bash\n#{body}\n")
      File.chmod(0o755, File.join(path, name))
    end
    Open3.capture3({ "PATH" => path }.merge(env), File.join(path, "bash"), File.join(@root, "bin", "up"), *args,
                   unsetenv_others: true, chdir: @root)
  end

  it "writes @lan on Linux, keeping loopback and the Docker bridge range, and prints what it means now (1.79.0)" do
    stdout, stderr, status = run_up(linux)

    expect(status).to be_success
    expect(stderr).to be_empty
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_HOSTS=@lan (detected)")
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_IPS=127.0.0.0/8,::1,172.16.0.0/12,@lan (detected)")
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_ORIGINS unset")
    expect(stdout).to include("@lan is expanded by graph_mem from its default-route interface (tunnels and bridges give none); bin/up sees: synth-box,synth-box.local,10.9.8.18 · 10.9.8.0/24")
  end

  it "detects the same on macOS from route, ipconfig and ifconfig" do
    stdout, _stderr, status = run_up(macos)

    expect(status).to be_success
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_HOSTS=synth-mac,synth-mac.local,172.20.1.5 (detected)")
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_IPS=127.0.0.0/8,::1,172.16.0.0/12,172.20.0.0/16 (detected)")
  end

  it "passes a value from the environment through unchanged" do
    stdout, = run_up(linux, env: { "GRAPH_MEM_MCP_ALLOWED_HOSTS" => "env-host.test" })

    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_HOSTS=env-host.test (ENV)")
    expect(stdout).to include("172.16.0.0/12,@lan (detected)")
  end

  it "lets a .env line win over detection, but not a commented one" do
    dotenv = "# GRAPH_MEM_MCP_ALLOWED_HOSTS=commented.test\nGRAPH_MEM_MCP_ALLOWED_IPS=\"127.0.0.0/8,::1,10.9.0.0/16\"\n"
    stdout, = run_up(linux, dotenv: dotenv)

    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_IPS=127.0.0.0/8,::1,10.9.0.0/16 (.env)")
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_HOSTS=@lan (detected)")
  end

  it "prefers the environment over .env" do
    stdout, = run_up(linux, env: { "GRAPH_MEM_MCP_ALLOWED_IPS" => "127.0.0.1" }, dotenv: "GRAPH_MEM_MCP_ALLOWED_IPS=10.9.0.0/16\n")

    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_IPS=127.0.0.1 (ENV)")
  end

  it "leaves the IPs to the defaults for a public address on macOS, but still sets the hosts" do
    public_mac = macos.merge("ipconfig" => macos["ipconfig"].sub("172.20.1.5", "192.0.2.18"),
                             "ifconfig" => macos["ifconfig"].sub("172.20.1.5", "192.0.2.18"))
    stdout, _stderr, status = run_up(public_mac)

    expect(status).to be_success
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_HOSTS=synth-mac,synth-mac.local,192.0.2.18 (detected)")
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_IPS unset (built-in default: 192.0.2.18 is not a private address)")
  end

  it "still writes @lan on Linux for a public address: graph_mem reads the LAN itself" do
    public_linux = linux.merge("ip" => linux["ip"].gsub("10.9.8.18", "192.0.2.18").gsub("10.9.8", "192.0.2"))
    stdout, = run_up(public_linux)

    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_IPS=127.0.0.0/8,::1,172.16.0.0/12,@lan (detected)")
    expect(stdout).to include("bin/up sees: synth-box,synth-box.local,192.0.2.18")
  end

  it "still writes @lan on Linux when detection fails" do
    stdout, stderr, = run_up(linux.merge("ip" => "echo garbage"))

    expect(stderr).to include("LAN detection failed")
    expect(stdout).to include("GRAPH_MEM_MCP_ALLOWED_HOSTS=@lan (detected)", "bin/up sees: no private LAN detected")
  end

  it "falls back to the built-in defaults with one stderr line when every tool is missing" do
    stdout, stderr, status = run_up({})

    expect(status).to be_success
    expect(stderr.lines.size).to eq(1)
    expect(stderr).to start_with("bin/up: LAN detection failed:").and include("using the built-in defaults")
    expect(stdout.lines.size).to eq(4)
    expect(stdout.lines).to all(match(/\AGRAPH_MEM_(MCP_ALLOWED|LOG_DRIVER)\w* unset \(built-in default: /))
  end

  it "falls back when the ip output can't be parsed" do
    _stdout, stderr, status = run_up(linux.merge("ip" => "echo garbage"))

    expect(status).to be_success
    expect(stderr).to include("LAN detection failed: unexpected ip route output")
  end

  it "runs docker compose up -d with the compose args and the detected values exported" do
    fake_docker = 'echo "docker $*"; echo "hosts=${GRAPH_MEM_MCP_ALLOWED_HOSTS-<unset>}"; echo "ips=${GRAPH_MEM_MCP_ALLOWED_IPS-<unset>}"'
    stdout, stderr, status = run_up(linux.merge("docker" => fake_docker), args: [ "--build" ],
                                    dotenv: "GRAPH_MEM_MCP_ALLOWED_IPS=10.9.0.0/16\n", env: { "GRAPH_MEM_MCP_ALLOWED_IPS" => "" })

    expect(status).to be_success
    expect(stdout.lines.map(&:chomp)).to eq([ "docker compose up -d --build", "hosts=@lan", "ips=<unset>" ])
    expect(stderr).to include("GRAPH_MEM_MCP_ALLOWED_IPS=10.9.0.0/16 (.env)")
  end

  describe "the app container's log driver" do
    # `docker info --format '{{.Name}}|{{.OperatingSystem}}'`: the daemon's own name and OS. The linux fakes'
    # hostname is Synth-Box, so this daemon is the host's own engine; any other docker call prints nothing.
    local_docker = 'if [ "$1" = info ]; then echo "Synth-Box|Ubuntu 24.04 LTS"; exit 0; fi'
    # A real unix socket stands in for the host's journald (bin/up only tests that the path is a socket).
    def with_journal_socket
      path = File.join(@root, "journal.sock")
      server = UNIXServer.new(path)
      yield path
    ensure
      server&.close
    end

    it "picks journald on Linux when the host's journald socket exists and the daemon is the host's own" do
      with_journal_socket do |socket|
        stdout, stderr, status = run_up(linux.merge("docker" => local_docker), env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket })

        expect(status).to be_success
        expect(stderr).to be_empty
        expect(stdout).to include("GRAPH_MEM_LOG_DRIVER=journald (detected)")
      end
    end

    # The driver runs in the daemon: Docker Desktop's VM has no journald, and a DOCKER_HOST or a context on
    # another machine answers with that machine's name (Graphy, #229).
    {
      "Docker Desktop" => [ 'echo "docker-desktop|Docker Desktop"', "the Docker daemon isn't this host's own engine" ],
      "a daemon on another machine" => [ 'echo "Synth-Other|Ubuntu 24.04 LTS"', "the Docker daemon isn't this host's own engine" ],
      "a daemon that doesn't answer" => [ "exit 1", "the Docker daemon didn't answer" ]
    }.each do |daemon, (info, reason)|
      it "keeps json-file on Linux with a journald socket when the daemon is #{daemon}" do
        with_journal_socket do |socket|
          stdout, = run_up(linux.merge("docker" => "if [ \"$1\" = info ]; then #{info}; fi"), env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket })

          expect(stdout).to include("GRAPH_MEM_LOG_DRIVER unset (built-in default: json-file; #{reason})")
        end
      end
    end

    # An explicit choice never waits on docker (Graphy, #229 round 2): a fake docker that records its calls.
    { "the environment" => [ { "GRAPH_MEM_LOG_DRIVER" => "json-file" }, nil, "ENV" ],
      ".env" => [ {}, "GRAPH_MEM_LOG_DRIVER=json-file\n", ".env" ] }.each do |source, (env, dotenv, label)|
      it "never asks docker when #{source} sets the driver" do
        with_journal_socket do |socket|
          calls = File.join(@root, "docker_calls")
          stdout, = run_up(linux.merge("docker" => "echo \"$*\" >> #{calls}; exit 1"), env: env.merge("GRAPH_MEM_JOURNAL_SOCKET" => socket), dotenv: dotenv)

          expect(stdout).to include("GRAPH_MEM_LOG_DRIVER=json-file (#{label})")
          expect(File).not_to exist(calls)
        end
      end
    end

    it "gives up on a docker that doesn't answer after GRAPH_MEM_DOCKER_WAIT seconds, with no timeout(1)" do
      with_journal_socket do |socket|
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        stdout, = run_up(linux.merge("docker" => 'if [ "$1" = info ]; then exec sleep 30; fi'),
                         env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket, "GRAPH_MEM_DOCKER_WAIT" => "1" })

        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
        expect(stdout).to include("GRAPH_MEM_LOG_DRIVER unset (built-in default: json-file; the Docker daemon didn't answer)")
      end
    end

    # A typo in this spec knob falls back to 10 s instead of aborting bin/up under set -eu (Graphy, #230).
    %w[abc 1.5 -1 08].each do |wait|
      it "falls back to 10 s when GRAPH_MEM_DOCKER_WAIT is #{wait.inspect}, instead of aborting" do
        with_journal_socket do |socket|
          stdout, stderr, status = run_up(linux.merge("docker" => local_docker), env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket, "GRAPH_MEM_DOCKER_WAIT" => wait })

          expect(status).to be_success, stderr
          expect(stdout).to include("GRAPH_MEM_LOG_DRIVER=journald (detected)")
        end
      end
    end

    it "still asks docker, unbounded, when sleep is missing" do
      with_journal_socket do |socket|
        stdout, = run_up(linux.merge("docker" => local_docker), env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket }, without: %w[sleep])

        expect(stdout).to include("GRAPH_MEM_LOG_DRIVER=journald (detected)")
      end
    end

    it "keeps json-file on Linux without a journald socket" do
      stdout, = run_up(linux, env: { "GRAPH_MEM_JOURNAL_SOCKET" => File.join(@root, "absent.sock") })

      expect(stdout).to include("GRAPH_MEM_LOG_DRIVER unset (built-in default: json-file; no journald socket on this host)")
    end

    it "keeps json-file on macOS, journald socket or not" do
      with_journal_socket do |socket|
        stdout, = run_up(macos, env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket })

        expect(stdout).to include("GRAPH_MEM_LOG_DRIVER unset (built-in default: json-file; journald is Linux only)")
      end
    end

    it "lets the environment choose the driver over .env and detection" do
      with_journal_socket do |socket|
        stdout, = run_up(linux, env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket, "GRAPH_MEM_LOG_DRIVER" => "json-file" }, dotenv: "GRAPH_MEM_LOG_DRIVER=journald\n")

        expect(stdout).to include("GRAPH_MEM_LOG_DRIVER=json-file (ENV)")
      end
    end

    it "lets .env choose the driver over detection" do
      with_journal_socket do |socket|
        stdout, = run_up(linux, env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket }, dotenv: "GRAPH_MEM_LOG_DRIVER=\"json-file\"\n")

        expect(stdout).to include("GRAPH_MEM_LOG_DRIVER=json-file (.env)")
      end
    end

    it "exports the detected driver to compose" do
      with_journal_socket do |socket|
        stdout, = run_up(linux.merge("docker" => "#{local_docker}\necho \"driver=${GRAPH_MEM_LOG_DRIVER-<unset>}\""), env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket }, args: [])

        expect(stdout.lines.map(&:chomp)).to eq([ "driver=journald" ])
      end
    end

    it "leaves a driver from .env to compose itself (unset in its environment)" do
      with_journal_socket do |socket|
        stdout, = run_up(linux.merge("docker" => 'echo "driver=${GRAPH_MEM_LOG_DRIVER-<unset>}"'), env: { "GRAPH_MEM_JOURNAL_SOCKET" => socket },
                                                                                                       dotenv: "GRAPH_MEM_LOG_DRIVER=json-file\n", args: [])

        expect(stdout.lines.map(&:chomp)).to eq([ "driver=<unset>" ])
      end
    end
  end

  it "documents --print in --help" do
    stdout, _stderr, status = run_up({}, args: [ "--help" ])

    expect(status).to be_success
    expect(stdout).to include("Usage: bin/up [--print] [compose args...]")
    expect(stdout).to include("GRAPH_MEM_LOG_DRIVER", "journald", "json-file")
  end

  it "is valid bash, and shellcheck-clean when shellcheck is installed" do
    _out, err, status = Open3.capture3("bash", "-n", script)
    expect(status).to be_success, err

    shellcheck = which("shellcheck")
    skip "shellcheck isn't installed" unless shellcheck
    out, _err, status = Open3.capture3(shellcheck, script)
    expect(status).to be_success, out
  end
end
