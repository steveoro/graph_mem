# frozen_string_literal: true

require "rails_helper"

# Format and schema versions (relation lifecycle plan, item 8, answers 7, 10 and 16; knowledge consolidation
# plan, R4-1c): this app writes v3, imports v2, and still reads v1, whose own guard refuses it on this
# schema; from v2 on the validator doesn't compare the max_schema ceiling a script carries, since the
# import checks this app's own, so moving it (a later non-graph migration) leaves the scripts made before
# it valid.
RSpec.describe "graph_mem-sql format and schema versions" do
  let!(:project) { fs_project!("SynthApp") }
  let!(:widget) { fs_member!(project, "SynthWidget", "Component") }
  let(:script) { sql_export_v2(project) }
  let(:here) { ActiveRecord::Base.connection.select_value("SELECT MAX(version) FROM schema_migrations") }
  let(:ceiling) { SqlExport::Template::MAX_SCHEMA.fetch(2) }

  def refuses(text, message = /fixed part of the script differs/)
    expect { SqlImport::Validator.validate(text) }.to raise_error(SqlImport::Validator::Invalid, message)
  end

  # A v1 script as graph_mem 1.96 writes it: v1's fixed text around a data part (its meta rows only,
  # all a 1.97 target needs to refuse it).
  def v1_script
    template = SqlExport::Template.new(1)
    quote = ActiveRecord::Base.connection.method(:quote)
    meta = { "format" => "1", "app" => "1.96.1", "schema" => "20261124120000", "exported_at" => "2026-11-30T10:00:00Z", "roots" => '["SynthApp"]' }
    body = "#{template.before_data}INSERT INTO gm_stage_meta (k, v) VALUES\n" \
           "#{meta.map { |key, value| "(#{quote.call(key)}, #{quote.call(value)})" }.join(",\n")};\n#{template.after_data}"
    "-- graph_mem-sql v1\n-- app: 1.96.1\n-- schema: 20261124120000\n-- sha256: #{Digest::SHA256.hexdigest(body)}\n#{body}"
  end

  it "refuses a v1 script on this schema with v1's own guard, writing nothing: upgrade graph_mem on the source machine" do
    parsed = SqlImport::Validator.validate(v1_script)
    snapshot = graph_snapshot

    expect(parsed.version).to eq(1)
    expect { SqlImport::Executor.call(parsed) }.to raise_error(
      SqlImport::Executor::Refused,
      "graph_mem-sql v1 supports schemas up to 20261124120000, this database is at schema #{here}; " \
      "upgrade graph_mem on the source machine and export again"
    )
    expect(graph_snapshot).to eq(snapshot)
    expect(OperationProgress.count).to eq(0)
  end

  it "keeps v1's fixed text byte for byte, its ceiling included" do
    refuses(resign(v1_script.gsub("20261124120000,", "20991231000000,").sub("here > '20261124120000'", "here > '20991231000000'")))
  end

  it "writes v3" do
    expect(SqlImport::Validator.validate(sql_export(project))).to have_attributes(version: 3)
  end

  it "imports a v2 script made before R4-1c, with no label, link, seed or label count" do
    fact = fs_observe!(widget, "SynthWidget renders tiles.")
    kc_assign!(fact, "retry policy", source: "operator")
    exported = script
    sql_delete_tree!(project)
    TopicLabel.delete_all

    result = sql_import(exported)

    expect(sql_counts(result)).to eq("entities/new" => 2, "observations/new" => 1, "relations/new" => 1)
    expect([ TopicLabel.count, TopicAssignment.count, FactResolution.count ]).to eq([ 0, 0, 0 ])
    expect(OperationProgress.find_by!(operation_id: result.operation_id)).to have_attributes(message: "graph_mem-sql v2 import",
                                                                                            details: include("format_version" => 2))
  end

  it "refuses a v2 script with an INSERT into a label table, and a v3 one with a table of its own" do
    label = "INSERT INTO gm_stage_labels (sk, label_key, label, label_group) VALUES\n(1, 'cache', 'cache', 'theme');\n"
    first = "INSERT INTO gm_stage_meta "

    refuses(resign(script.sub(first, "#{label}#{first}")), /expected an INSERT INTO a staging table, found "sk, label_key/)
    current = sql_export(project)
    expect(SqlImport::Validator.validate(resign(current.sub(first, "#{label}#{first}"))).data_statements.first).to start_with("INSERT INTO gm_stage_labels ")
    refuses(resign(current.sub(first, "#{label.sub('gm_stage_labels', 'gm_stage_label_rows')}#{first}")), /expected an INSERT INTO a staging table/)
    refuses(resign(current.sub(first, "#{label.sub('gm_stage_labels', 'topic_labels')}#{first}")), /expected an INSERT INTO a staging table/)
  end

  it "imports a v2 script made before a later migration moved MAX_SCHEMA: the ceiling is the importing app's" do
    exported = script
    before_move = ceiling
    later = "20991231000000"
    ActiveRecord::Base.connection.execute("INSERT INTO schema_migrations (version) VALUES ('#{later}')")
    stub_const("SqlExport::Template::MAX_SCHEMA", SqlExport::Template::MAX_SCHEMA.merge(2 => later))
    sql_delete_tree!(project)

    expect(exported).to include("supports schemas up to #{before_move}, this database").and(include("here > '#{before_move}'"))
    expect(SqlExport::Template.new(2).after_data).to include("here > '#{later}'")
    expect(SqlImport::Validator.validate(exported).version).to eq(2)
    expect(sql_counts(sql_import(exported))).to include("entities/new" => 2, "relations/new" => 1)
  end

  it "still refuses an edited v2 fixed text, and a ceiling that is not one schema version in both places" do
    refuses(resign(script.sub("ELSEIF here > '#{ceiling}'", "ELSEIF here < '#{ceiling}'")))
    refuses(resign(script.sub("here > '#{ceiling}'", "here > '#{ceiling.chop}x'")))
    refuses(resign(script.sub("here > '#{ceiling}'", "here > '20991231000000'")))
    refuses(resign(script.sub("WHERE s.root_sk = 0;", "WHERE s.root_sk >= 0;")))

    moved = resign(script.sub("here > '#{ceiling}'", "here > '20991231000000'").sub("up to #{ceiling},", "up to 20991231000000,"))
    expect(SqlImport::Validator.validate(moved).version).to eq(2)
  end

  it "refuses a v2 script on a graph_mem that reads v1 only (a 1.96 target): upgrade it first" do
    exported = script
    stub_const("SqlExport::Template::MAX_SCHEMA", SqlExport::Template::MAX_SCHEMA.slice(1))

    refuses(exported, "graph_mem-sql v2 is not known to this graph_mem (it reads v1)")
  end

  it "refuses a v3 script on a graph_mem that reads v1 and v2 only (a 1.101.0 target): upgrade it first" do
    exported = sql_export(project)
    stub_const("SqlExport::Template::MAX_SCHEMA", SqlExport::Template::MAX_SCHEMA.slice(1, 2))

    refuses(exported, "graph_mem-sql v3 is not known to this graph_mem (it reads v1, v2)")
  end
end
