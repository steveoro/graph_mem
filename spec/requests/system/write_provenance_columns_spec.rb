# frozen_string_literal: true

require "rails_helper"

# Relation lifecycle plan, item 9 and answer 12, shown in R2-3: System › Activity and the audit log page
# show a write's MCP tool and request id; the request id links to the audit rows of the change set the
# call's writes share.
RSpec.describe "System › write provenance columns", type: :request do
  let!(:entity) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }
  let(:request_id) { "synth-request-0001-#{SecureRandom.hex(4)}" }
  let!(:written) do
    Current.set(actor: "mcp:synth-agent", tool_name: "graph_write", request_id: request_id) do
      ChangeSet.record(kind: "graph.write", summary: "wrote 2 observations to SynthWidget") do |context|
        2.times { |index| MemoryObservation.create!(memory_entity: entity, content: "SynthWidget fact #{index}.") }
        context
      end
    end
    ChangeSet.find_by!(kind: "graph.write")
  end
  let!(:operator_set) do
    Current.set(actor: "operator:synth@127.0.0.1") do
      ChangeSet.record(kind: "api.write") { MemoryObservation.create!(memory_entity: entity, content: "SynthWidget renders fast.") }
    end
    ChangeSet.find_by!(kind: "api.write")
  end

  before { sign_in_operator }

  it "shows the tool and the request id on Activity, the request id linking to that change set's audit rows" do
    get system_activity_path

    doc = Nokogiri::HTML(response.body)
    row = doc.at_css("[data-testid='activity-row-#{written.uuid}']")
    expect(row.at_css("[data-testid='activity-tool']").text).to eq("graph_write")
    link = row.at_css("[data-testid='activity-request'] a")
    expect(link.text).to eq("#{request_id.first(8)}…")
    expect(link["title"]).to eq(request_id)
    expect(link["href"]).to eq(system_audit_log_path(change_set_id: written.id, since_days: "all"))
    other = doc.at_css("[data-testid='activity-row-#{operator_set.uuid}']")
    expect(other.at_css("[data-testid='activity-tool']").text).to eq("—")
    expect(other.at_css("[data-testid='activity-request']").text).to eq("—")
    expect(doc.css("th").map(&:text)).to include("Tool", "Request")
  end

  it "filters the audit log by change set, with the tool and the request id on each row" do
    get system_audit_log_path(change_set_id: written.id, since_days: "all")

    doc = Nokogiri::HTML(response.body)
    rows = doc.css("tr[id^='audit-log-']")
    expect(rows.size).to eq(2)
    expect(rows.map { |row| row.at_css("[data-testid='audit-log-tool']").text }.uniq).to eq([ "graph_write" ])
    expect(rows.map { |row| row.at_css("[data-testid='audit-log-request'] a")["title"] }.uniq).to eq([ request_id ])
    expect(doc.at_css("[data-testid='audit-log-change-set-filter']").text).to include("change set ##{written.id}")
    expect(doc.at_css("input[type='hidden'][name='change_set_id']")["value"]).to eq(written.id.to_s)

    get system_audit_log_path(since_days: "all")
    expect(Nokogiri::HTML(response.body).css("tr[id^='audit-log-']").size).to eq(AuditLog.count)
  end
end
