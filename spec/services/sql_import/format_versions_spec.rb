# frozen_string_literal: true

require "rails_helper"

# Format and schema versions (relation lifecycle plan, item 8, answers 7, 10 and 16): this app writes
# v2 and still reads v1, whose own guard refuses it on this schema; from v2 on the validator doesn't
# compare the max_schema ceiling a script carries, since the import checks this app's own, so moving it
# (a later non-graph migration) leaves the scripts made before it valid.
RSpec.describe "graph_mem-sql format and schema versions" do
  let!(:project) { fs_project!("SynthApp") }
  let!(:widget) { fs_member!(project, "SynthWidget", "Component") }
  let(:script) { sql_export(project) }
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
end
