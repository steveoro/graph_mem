# frozen_string_literal: true

require "rails_helper"

# docker-compose.yml is where the container's configuration enters, so every variable it reads
# has to be documented: in the README's Environment Variables table and in .env.example.
RSpec.describe "environment variable docs" do
  let(:root) { Rails.root }
  # HOME is the system's own variable (the scan root's fallback), not graph_mem's.
  let(:compose_vars) { root.join("docker-compose.yml").read.scan(/\$\{([A-Z][A-Z0-9_]*)/).flatten.uniq - %w[HOME] }
  let(:readme_table) { root.join("README.md").read[/^## Environment Variables\n(.*?)^## /m, 1] }

  it "reads some variables from docker-compose.yml" do
    expect(compose_vars).to include("DB_PASSWORD", "DREAM_STATE_SLICE_SECONDS")
  end

  it "lists every compose variable in the README's Environment Variables table" do
    missing = compose_vars.reject { |name| readme_table.include?("| `#{name}` |") }
    expect(missing).to be_empty, "README.md's Environment Variables table lacks: #{missing.join(', ')}"
  end

  it "shows every compose variable in .env.example, set or commented out" do
    example = root.join(".env.example").read
    missing = compose_vars.reject { |name| example.match?(/^#?\s*#{name}=/) }
    expect(missing).to be_empty, ".env.example lacks: #{missing.join(', ')}"
  end
end
