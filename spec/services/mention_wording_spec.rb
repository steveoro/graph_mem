# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2 (relation discovery plan, item 2): every row of the plan's example table, and every
# phrase of answer 13 (and 29) read to its seed key, so a seed row can't silently match nothing.
RSpec.describe MentionWording do
  let(:entities) do
    { "SynthStep" => "Step", "SynthTask" => "Task", "SynthIssue" => "Issue", "SynthIssue2" => "Issue",
      "SynthFix" => "PossibleSolution", "SynthService" => "Service", "SynthCache" => "Service" }
      .to_h { |name, type| [ name, MemoryEntity.create!(name: name, entity_type: type) ] }
      .merge("SynthExport::Scope" => MemoryEntity.create!(name: "SynthExport::Scope", entity_type: "CodeItem", aliases: "Scope"))
  end

  def reading(text, holder, mentioned)
    described_class.new(text, entities.values).read(entities.fetch(mentioned), holder: entities.fetch(holder))
  end

  def verb(text, holder, mentioned) = reading(text, holder, mentioned).verb

  describe "the plan's example table" do
    {
      [ "Added SynthService to cache the lookups.", "SynthStep", "SynthService" ] => "add",
      [ "Implemented the new SynthService and SynthCache.", "SynthTask", "SynthService" ] => "implement",
      [ "Implemented the new SynthService and SynthCache.", "SynthTask", "SynthCache" ] => "implement",
      [ "Refactored SynthService to read from SynthCache.", "SynthStep", "SynthService" ] => "refactor",
      [ "Refactored SynthService to read from SynthCache.", "SynthStep", "SynthCache" ] => "other_subject",
      [ "Fixes SynthIssue by warming SynthCache at boot.", "SynthFix", "SynthIssue" ] => "fix",
      [ "Fixes SynthIssue by warming SynthCache at boot.", "SynthFix", "SynthCache" ] => "warm",
      [ "Blocked by SynthTask's migration.", "SynthStep", "SynthTask" ] => "block by",
      [ "Caused by SynthCache's expiry.", "SynthIssue", "SynthCache" ] => "cause by",
      [ "Fixed by SynthFix's patch.", "SynthIssue", "SynthFix" ] => "fix by",
      [ "Due to SynthCache dropping keys.", "SynthIssue", "SynthCache" ] => "due to",
      [ "Tested v2 of SynthService.", "SynthStep", "SynthService" ] => "none",
      [ "SynthService now calls SynthCache.", "SynthStep", "SynthCache" ] => "other_subject",
      # Negated (PR #236 review): a negator in the clause before the name, never the verb.
      [ "Never touched SynthService here.", "SynthStep", "SynthService" ] => "negated",
      [ "Did not fix SynthIssue yet.", "SynthFix", "SynthIssue" ] => "negated",
      [ "Not caused by SynthService.", "SynthIssue", "SynthService" ] => "negated",
      [ "Didn't add SynthCache.", "SynthStep", "SynthCache" ] => "negated",
      [ "Used SynthCache instead of SynthService.", "SynthStep", "SynthService" ] => "negated",
      [ "Used SynthCache instead of SynthService.", "SynthStep", "SynthCache" ] => "use"
    }.each do |(text, holder, mentioned), key|
      it "reads #{text.inspect} on #{holder} as #{key} for #{mentioned}" do
        expect(verb(text, holder, mentioned)).to eq(key)
      end
    end

    it "reads every negator of the closed list, whole words in any case, and only in the name's clause" do
      { "Added no SynthService." => "negated", "Neither SynthCache nor SynthService." => "negated",
        "Built it without SynthService." => "negated", "Kept SynthCache rather than SynthService." => "negated",
        "Wasn’t caused by SynthService." => "negated", "NEVER added SynthService." => "negated",
        "SynthService was not added." => "negated", "Not sure, but added SynthService." => "negated",
        "Notably added SynthService." => "add", "Not yet. Added SynthService." => "add",
        "Added no-op guards to SynthService." => "guard to" }.each do |text, key|
        expect(verb(text, "SynthStep", "SynthService")).to eq(key), text
      end
    end

    it "reads cannot and neither as negators (PR #236, round 2)" do
      { [ "Cannot use SynthCache.", "SynthCache" ] => "negated",
        [ "Cannot reproduce with SynthService.", "SynthService" ] => "negated",
        [ "Neither SynthCache nor SynthService changed.", "SynthCache" ] => "negated" }.each do |(text, mentioned), key|
        expect(verb(text, "SynthStep", mentioned)).to eq(key), text
      end
    end

    it "counts a passive as its verb: \"SynthService was added in this step.\" is add, passive" do
      expect(reading("SynthService was added in this step.", "SynthStep", "SynthService")).to have_attributes(verb: "add", passive: true)
    end

    it "reads \"scope\" for SynthExport::Scope as a plain word, and its full name as distinctive" do
      expect(reading("Limit the scope of the export.", "SynthTask", "SynthExport::Scope").distinctive).to be(false)
      expect(reading("Limit SynthExport::Scope to the export.", "SynthTask", "SynthExport::Scope").distinctive).to be(true)
    end

    it "keeps the list: \"Added SynthService, SynthCache and SynthTask\" counts add for the last one" do
      expect(verb("Added SynthService, SynthCache and SynthTask.", "SynthStep", "SynthTask")).to eq("add")
      expect(verb("Updated SynthService, SynthCache, and SynthTask.", "SynthStep", "SynthTask")).to eq("update")
      expect(verb("Or SynthService.", "SynthStep", "SynthService")).to eq("none")
    end

    it "leaves a key outside its alphabet as none (markup, a TODO, a third word)" do
      expect(verb("**Added** SynthService", "SynthStep", "SynthService")).to eq("none")
      expect(verb("TODO: SynthService", "SynthStep", "SynthService")).to eq("none")
    end

    it "reads nothing for an entity the text doesn't name (a stale path)" do
      expect(verb("Nothing here.", "SynthStep", "SynthService")).to be_nil
    end
  end

  describe "answer 13's and answer 29's phrases, to their seed keys" do
    {
      "Added SynthService." => "add", "Implemented SynthService." => "implement", "Built SynthService." => "build",
      "Created SynthService." => "create", "Introduced SynthService." => "introduce", "Wrote SynthService." => "write",
      "Refactored SynthService." => "refactor", "Updated SynthService." => "update", "Touched SynthService." => "touch",
      "Changed SynthService." => "change"
    }.each do |text, key|
      it("reads #{text.inspect} as #{key}") { expect(verb(text, "SynthStep", "SynthService")).to eq(key) }
    end

    {
      "Fixed SynthIssue." => "fix", "Solved SynthIssue." => "solve", "Resolved SynthIssue." => "resolve",
      "Worked around SynthIssue." => "work around"
    }.each do |text, key|
      it("reads #{text.inspect} as #{key}") { expect(verb(text, "SynthFix", "SynthIssue")).to eq(key) }
    end

    {
      "Caused by SynthCache." => "cause by", "Due to SynthCache." => "due to", "Because of SynthCache." => "because of",
      "Regression from SynthCache." => "regression from"
    }.each do |text, key|
      it("reads #{text.inspect} as #{key}") { expect(verb(text, "SynthIssue", "SynthCache")).to eq(key) }
    end

    {
      "Needs SynthTask." => "need", "Requires SynthTask." => "require", "Depends on SynthTask." => "depend on",
      "Relies on SynthTask." => "rely on", "Blocked by SynthTask." => "block by", "Waits for SynthTask." => "wait for"
    }.each do |text, key|
      it("reads #{text.inspect} as #{key}") { expect(verb(text, "SynthStep", "SynthTask")).to eq(key) }
    end
  end

  describe ".base" do
    it "reduces the forms item 2 names, and keeps a word that isn't a verb form" do
      expect(%w[added built fixes wrote relies caused updated changed required solved using deleted due because regression]
               .map { |word| described_class.base(word) })
        .to eq(%w[add build fix write rely cause update change require solve use delete due because regression])
    end
  end
end
