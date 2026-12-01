# frozen_string_literal: true

require "rails_helper"

# A group's header (relation lifecycle plan, item 10.4): an "Outdated by a fact" card was seen with
# "#—", the header of a group whose anchor is NULL. A row seeded through seed_report on a Project root
# is anchored to the Project, so that render's item had no entity_id (a row seeded without one, or
# created without seed_report, has no anchor either): such a group is named from its payload, on Review
# & Fix and in Home's digest.
RSpec.describe "Review & Fix › a group's header", type: :request do
  let!(:project) { fs_project!("SynthApp") }
  let!(:fact) { fs_fact!(project, "SynthApp serves its API over HTTPS only.") }
  let!(:old) { fs_observe!(project, "SynthApp serves its API over plain HTTP.") }

  before { sign_in_operator }

  # A fact_supersede item as FactSupersede::Proposals.item writes it, both facts on the Project root.
  def item
    { "kind" => "fact_supersede", "fact_observation_id" => fact.id, "observation_id" => old.id, "fact_content" => fact.content,
      "fact_entity_name" => project.name, "content" => old.content, "entity_id" => project.id, "entity_name" => project.name,
      "project_id" => project.id, "project_name" => project.name, "verdict" => "superseded", "confidence" => 0.9,
      "signals" => { "scoped" => true } }
  end

  def seed(item) = CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [ item ]).sole

  def headers
    get review_path(view: "kind", kind: "fact_supersede")
    Nokogiri::HTML5.fragment(response.body).css("[data-testid='review-group'] .review-group__head strong").map(&:text)
  end

  def digest_names
    get home_section_path(:digest)
    Nokogiri::HTML5.fragment(response.body).css("[data-testid='home-digest-row'] .home-list__main").map(&:text)
  end

  it "anchors a row seeded on a Project root to the Project, and names the group after it" do
    row = seed(item)

    expect(row.anchor_entity_id).to eq(project.id)
    expect(headers).to eq([ "SynthApp" ])
  end

  it "names a group with no anchor from its payload, on Review & Fix and in Home's digest, and #— only when nothing names one" do
    row = seed(item.except("entity_id"))
    row.update_columns(priority: 100) # in the digest's attention list

    expect(row.anchor_entity_id).to be_nil
    expect(headers).to eq([ "SynthApp" ])
    expect(digest_names).to eq([ "SynthApp" ])

    row.update_columns(payload: row.payload.except("fact_entity_name", "entity_name"))
    expect(headers).to eq([ "#—" ])
  end
end
