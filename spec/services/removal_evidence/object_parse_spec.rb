# frozen_string_literal: true

require "rails_helper"

# R2-2 (docs/plans/done/relation-lifecycle-plan.md, item 7): the object parse every example sentence of the
# plan names, as accepted (the entity is what was removed) or left, and the replacement it finds.
RSpec.describe RemovalEvidence::ObjectParse do
  let!(:app) { fs_project!("SynthApp") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:old_lib) { MemoryEntity.create!(name: "OldLib", entity_type: "Gem") }

  def parse(text) = described_class.call(text, entity: lib, project: app)

  {
    "SynthApp removed SynthLib." => nil,
    "The team dropped the SynthLib gem last week." => nil,
    "SynthApp migrated away from the old SynthLib" => nil,
    "SynthApp replaced SynthLib with SynthParser." => "SynthParser",
    "We replaced the legacy SynthLib library by the SynthParser gem" => "SynthParser",
    "SynthApp migrated away from SynthLib to SynthParser; parsing is faster." => "SynthParser",
    "We dropped SynthLib in favour of a faster SynthParser, finally." => "SynthParser",
    "removed SynthLib from the Gemfile" => nil,
    "removed SynthLib from SynthApp and moved on" => nil,
    "Removed SynthLib, no longer used" => nil
  }.each do |text, replacement|
    it "names SynthLib as the object of #{text.inspect}#{replacement ? ", replaced by #{replacement}" : ''}" do
      result = parse(text)

      expect(result.object).to be(true)
      expect(result.replacement&.name).to eq(replacement)
    end
  end

  [
    "removed SynthLib's wrapper",
    "dropped the SynthLib adapter",
    "removed SynthLib from the test helpers",
    "dropped SynthLib in the CLI",
    "migrated away from OldLib to SynthLib",
    "switched away from OldLib to SynthLib",
    "dropped OldLib for SynthLib",
    "removed OldLib; SynthLib handles parsing now",
    "SynthLib was removed"
  ].each do |text|
    it "leaves #{text.inspect}: SynthLib is not what was removed" do
      expect(parse(text)).to have_attributes(object: false, replacement: nil)
    end
  end

  it "names only an entity of the project or a global one as the replacement, and never the removed entity" do
    other_app = fs_project!("SynthOtherApp")
    fs_member!(other_app, "SynthCodec", "Gem")

    expect(parse("replaced SynthLib with SynthCodec").replacement).to be_nil
    expect(parse("replaced SynthLib with SynthLib 3").replacement).to be_nil
    expect(parse("replaced SynthLib with OldLib and SynthParser").replacement).to eq(old_lib)
  end

  describe "the replacement's candidates" do
    # [result, the MemoryEntity rows the parse loaded]
    def loaded_by(text)
      loaded = 0
      count = ->(*, payload) { loaded += payload[:record_count] if payload[:class_name] == "MemoryEntity" }
      result = ActiveSupport::Notifications.subscribed(count, "instantiation.active_record") { parse(text) }
      [ result.replacement, loaded ]
    end

    it "reads a short or filler word only as the start of a name, never as part of an alias" do
      30.times { |i| MemoryEntity.create!(name: "SynthAliased#{i}", entity_type: "Gem", aliases: "alpha-the-go-#{i}") }

      expect(loaded_by("replaced SynthLib with a SynthParser")).to eq([ parser, 1 ])   # short and a filler
      expect(loaded_by("replaced SynthLib with the SynthParser")).to eq([ parser, 1 ]) # a filler of 3 letters
      expect(loaded_by("replaced SynthLib with go SynthParser")).to eq([ parser, 1 ])  # short, not a filler
    end

    it "reads a word of three letters as a full word: it finds an entity through its alias" do
      frontend = MemoryEntity.create!(name: "SynthFrontend", entity_type: "Framework", aliases: "vue")

      expect(parse("replaced SynthLib with vue").replacement).to eq(frontend)
    end

    it "escapes LIKE wildcards in a clause word" do
      MemoryEntity.create!(name: "SynthXkit", entity_type: "Gem")

      expect(loaded_by("replaced SynthLib with synth_kit")).to eq([ nil, 0 ])
    end

    it "finds a name the word scan splits into a short first fragment" do
      [ "C++ Runtime", "O'Reilly Kit", "Zürich Lib", "Go kit" ].each do |name|
        entity = MemoryEntity.create!(name: name, entity_type: "Gem")

        expect(parse("replaced SynthLib with #{name}").replacement).to eq(entity)
      end
    end
  end

  it "reads the entity's aliases as its terms" do
    lib.update!(aliases: "synth-lib")

    expect(parse("SynthApp no longer uses synth-lib.").object).to be(true)
  end
end
