# frozen_string_literal: true

namespace :llm do
  # Agent-CLI PR4: asks the host bridge for its health once and prints one line per profile (no
  # path, no token): the CLI version, the version its gate passed with, and why it isn't usable.
  # Reads LLM_BRIDGE_URL and LLM_BRIDGE_TOKEN_FILE like the app.
  desc "Report whether the LLM host bridge is configured and reachable, and each profile's gate"
  task bridge_probe: :environment do
    probe = Llm::BridgeProbe.call(chains: true)
    chain_lines = probe[:chains].map do |task, models|
      listed = models.map { |entry| "#{entry[:profile]} #{entry[:model].presence || '(no model)'}#{' (NOT TESTED)' if entry[:tested] == false}" }
      "  chain #{task}: #{listed.join(', ')}"
    end
    unless probe[:reachable]
      puts "bridge: #{probe[:configured] ? 'not reachable' : 'not configured'} (#{probe[:reason]})"
      puts chain_lines if chain_lines.any?
      next
    end

    puts "bridge: reachable (version #{probe[:bridge_version] || '?'})"
    probe[:profiles].each do |name, info|
      gate = info[:gate_result] ? "#{info[:gate_result]} (passed on #{info[:passed_on] || '?'} with #{info[:gate_cli_version] || '?'})" : "none"
      cli = info[:cli_ok] ? "found (#{info[:cli_version] || '?'})" : "missing"
      flags = ": #{info[:missing_flags].join(' ')}" if info[:missing_flags].present?
      usable = info[:gate_ok] ? "usable" : "not usable (#{info[:reason] || 'other'}#{flags})"
      puts "  #{name}: cli #{cli}, gate #{gate}, #{usable}#{', TRIPPED' if info[:tripped]}"
    end
    puts chain_lines if chain_lines.any?
  end
end
