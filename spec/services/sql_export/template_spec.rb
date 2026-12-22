# frozen_string_literal: true

require "rails_helper"

RSpec.describe SqlExport::Template do
  subject(:template) { described_class.new }

  let(:text) { template.before_data + template.after_data }

  it "supports the current schema in every version that still imports: a migration adds a format version, or moves max_schema" do
    latest = Rails.root.glob("db/migrate/*.rb").map { |path| path.basename.to_s[/\A\d+/] }.max
    behind = described_class::MAX_SCHEMA.select { |version, schema| version >= described_class::CEILING_MASKED_FROM && schema < latest }.keys

    expect(described_class::MAX_SCHEMA.keys).to eq([ 1, 2, 3 ])
    expect(behind).to be_empty,
      "db/migrate is at #{latest}: if the migration touches memory_entities, memory_observations or memory_relations, " \
      "add lib/graph_mem/sql_exchange/v#{described_class::CURRENT_VERSION + 1}; otherwise move MAX_SCHEMA of v#{behind.join(', v')}"
  end

  # A script carries its version's text and is compared with it: another text would refuse the scripts out there.
  it "keeps the files of the released versions v1, v2 and v3 as they were" do
    digests = [ 1, 2, 3 ].map do |version|
      Digest::SHA256.hexdigest(described_class::ROOT.join("v#{version}").glob("*.sql").sort.map(&:read).join)
    end

    expect(digests).to eq(%w[05548df89c7481f7ee22da33c8f0f09a2c9cdd858ebb7874f817624adafd9a20 97934dbfe6a769ca9f62baf8ace02b00d874e201c65d21e3bef3ea345c4a75fa
                             724b4766746dfd9ec578fd95f4deb0bea70f7fda9dea64da36cbc9644310553a])
    expect(described_class.new(1).after_data).to end_with(described_class::ROOT.join("v1/08_report.sql").read)
    expect(described_class.new(2).after_data).to include(described_class::ROOT.join("v2/06_checks.sql").read)
  end

  it "merges the labels after the relations in v3 only, with each version's staging tables" do
    parts = [ 2, 3 ].to_h { |version| [ version, described_class.new(version) ] }
    label_tables = %w[gm_stage_labels gm_stage_label_assignments gm_stage_fact_resolutions]

    expect(described_class::COLUMNS.keys.last(3)).to eq(label_tables)
    expect(label_tables.map { |table| parts[2].columns(table) }).to all(be_nil)
    expect(parts[2].after_data).not_to include("topic_labels")
    order = %w[memory_relations topic_assignments gm_check_ids audit_logs].map { |table| parts[3].after_data.index("INSERT INTO #{table} (") }
    expect(order).to eq(order.sort).and(all(be_present))
  end

  it "takes the lock ProjectMembership takes, before the transaction" do
    lock = template.statements(:before_data).find { |statement| statement.start_with?("SET @gm_lock = GET_LOCK(") }
    expression = lock[/GET_LOCK\((CONCAT\(.*\)), 60\)\z/, 1]

    expect(ActiveRecord::Base.connection.select_value("SELECT #{expression}")).to eq(ProjectMembership.lock_name)
    expect(template.statements(:before_data).index(lock)).to be < template.statements(:before_data).index("START TRANSACTION")
    expect(template.statements(:before_data).count { |statement| template.client_only?(statement) }).to eq(2)
    expect(template.statements(:merge).last).to eq("COMMIT")
  end

  it "renders every placeholder and uses only temporary DDL, every gm_ table dropped first" do
    expect(text).not_to include("{{")
    statements = template.statements(:before_data) + template.statements(:guards) + template.statements(:merge)
    ddl = statements.grep(/\A(CREATE|ALTER|DROP|RENAME|TRUNCATE|GRANT)\b/i)
    expect(ddl).to all(match(/\A(CREATE|DROP) TEMPORARY TABLE /))
    expect(text).not_to match(/PROCEDURE|FUNCTION|TRIGGER|PREPARE|EXECUTE|LOAD_FILE|INTO OUTFILE|\bSLEEP\b/i)
    created = text.scan(/CREATE TEMPORARY TABLE (gm_\w+)/).flatten
    expect(template.drop_statement.scan(/gm_\w+/)).to match_array(created)
  end
end
