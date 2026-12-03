# frozen_string_literal: true

require "rails_helper"

# Step 6b of docs/plans/mariadb-vector-search-plan.md (PR H): the FULLTEXT channel's query, built from user
# text, keeps only word characters, and its SQL text never changes with the input.
RSpec.describe FulltextSearchStrategy do
  # The only shape a boolean string may have: tokens of word characters, each with `*`, `+` when required.
  FULLTEXT_SAFE_BOOLEAN = /\A\+?[[:word:]]{3,84}\*( \+?[[:word:]]{3,84}\*){0,7}\z/

  FULLTEXT_HOSTILE_INPUTS = {
    "operators" => "+synth -order <cache >ledger (gateway) ~report *builder* \"exact phrase\" @8 order** ++--",
    "operators only" => "+ - < > ( ) ~ * \" @ ++ -- <> () ~* \"\" @@ +-<>()~*\"@",
    "1-2 letter words only" => "a ui gm to x9 ab",
    "stopwords only" => "the for with this that from about",
    "a proximity search" => "\"synth order\" @3",
    "a distance operator alone" => "@distance @100",
    "quotes and SQL" => "o'brien\\' \" ; DROP TABLE memory_entities; -- ' OR 1=1 #",
    "backslashes and NUL" => "synth\\\\order\\0cache\u0000ledger",
    "a MATCH inside the text" => "') AGAINST('x') OR MATCH(name) AGAINST('",
    "very long" => Array.new(20_000) { |i| "tok#{i}" }.join(" "),
    "one huge word" => "x" * 100_000,
    "non-Latin" => "Città привет 東京駅 مرحبا Ελλάδα",
    "full-width operators" => "＋synth －order （cache） ＊",
    "emoji and symbols" => "synth 🚀🚀🚀 order ™®© ∑∏∫",
    "invalid UTF-8" => (+"synth \xff\xfe order \xc3").force_encoding(Encoding::UTF_8),
    "binary" => (+"synth\xe9order caf\xe9").force_encoding(Encoding::BINARY),
    "nil" => nil
  }.freeze

  describe ".boolean_query" do
    it "makes each word of 3 or more characters a prefix match, in query order" do
      expect(described_class.boolean_query("Order serv")).to eq("order* serv*")
      expect(described_class.boolean_query("Order serv", require_all: true)).to eq("+order* +serv*")
    end

    it "drops words of 1-2 letters and InnoDB's stopwords (unindexed: a required one would match nothing)" do
      expect(described_class.boolean_query("the ui of the synth order for gm")).to eq("synth* order*")
      expect(described_class.boolean_query("the for ui")).to be_nil
    end

    it "keeps a _-joined name whole (the index does too) and splits on hyphens and punctuation (as the index does)" do
      expect(described_class.boolean_query("synth_cache order-service,ledger.v2")).to eq("synth_cache* order* service* ledger*")
      expect(described_class.boolean_query("___ ____ -_-")).to be_nil
    end

    it "keeps each word once, downcased, at most #{described_class::MAX_TOKENS}" do
      expect(described_class.boolean_query("Synth SYNTH synth order")).to eq("synth* order*")
      expect(described_class.tokens(FULLTEXT_HOSTILE_INPUTS["very long"])).to eq(%w[tok0 tok1 tok2 tok3 tok4 tok5 tok6 tok7])
    end

    it "drops a word longer than the index keeps (#{described_class::MAX_TOKEN_LENGTH} characters)" do
      expect(described_class.boolean_query("x" * 84)).to eq("#{'x' * 84}*")
      expect(described_class.boolean_query("x" * 85)).to be_nil
    end

    it "strips every boolean operator, keeping the words around them" do
      expect(described_class.boolean_query(FULLTEXT_HOSTILE_INPUTS["operators"]))
        .to eq("synth* order* cache* ledger* gateway* report* builder* exact*")
      expect(described_class.boolean_query(FULLTEXT_HOSTILE_INPUTS["a proximity search"])).to eq("synth* order*")
      expect(described_class.boolean_query(FULLTEXT_HOSTILE_INPUTS["a distance operator alone"])).to eq("distance* 100*")
    end

    it "keeps letters of any script" do
      expect(described_class.boolean_query(FULLTEXT_HOSTILE_INPUTS["non-Latin"])).to eq("città* привет* 東京駅* مرحبا* ελλάδα*")
    end

    FULLTEXT_HOSTILE_INPUTS.each do |label, text|
      it "never raises, and gives nil or only word tokens with their own operators (#{label})" do
        [ false, true ].each do |require_all|
          query = described_class.boolean_query(text, require_all: require_all)
          expect(query).to be_nil.or(match(FULLTEXT_SAFE_BOOLEAN)), "#{label}: #{query.inspect}"
          expect(query.to_s.delete("+*")).not_to match(/[-<>()~"@'\\;]/)
        end
      end
    end

    it "is nil for operators only, 1-2 letter words only and stopwords only" do
      [ "operators only", "1-2 letter words only", "stopwords only", "nil" ].each do |label|
        expect(described_class.boolean_query(FULLTEXT_HOSTILE_INPUTS[label])).to be_nil, label
      end
    end
  end

  describe "#search" do
    # InnoDB FULLTEXT sees committed rows only: no wrapping transaction, explicit cleanup.
    self.use_transactional_tests = false

    let(:names) do
      { "Synth Order Service" => "billing-gateway", "Synth Service for Orders" => nil, "SynthParserKit" => nil,
        "synth_cache" => "Hot Store", "Synth Ordering Guide" => nil, "Synth Inventory" => nil }
    end
    let!(:entities) do
      EmbeddingService.suppress_inline_embeddings do
        names.to_h { |name, aliases| [ name, MemoryEntity.create!(name: name, entity_type: "Task", aliases: aliases) ] }
      end
    end

    after do
      MemoryEntity.where(id: entities.values.map(&:id)).delete_all
      CommittedRows.delete_audit_rows!(entity_ids: entities.values.map(&:id))
    end

    def found(query, **options) = described_class.new.search(query, limit: 20, **options).map { |id| MemoryEntity.find(id).name }

    it "finds words and word prefixes in any order, in names and aliases" do
      expect(found("service order", require_all: true)).to contain_exactly("Synth Order Service", "Synth Service for Orders")
      expect(found("ord serv", require_all: true)).to contain_exactly("Synth Order Service", "Synth Service for Orders")
      expect(found("gateway billing")).to eq([ "Synth Order Service" ])
      expect(found("hot store")).to eq([ "synth_cache" ])
    end

    it "ranks the entities holding more of the words first; any word is enough unless every one is required" do
      expect(found("inventory synth").first).to eq("Synth Inventory")
      expect(found("inventory synth").size).to eq(names.size)
      expect(found("inventory ordering")).to contain_exactly("Synth Inventory", "Synth Ordering Guide")
      expect(found("inventory ordering", require_all: true)).to be_empty
    end

    it "can't split CamelCase or _-joined names, or see words of 1-2 letters (the LIKE matching still does)" do
      expect(found("parser kit")).to be_empty
      expect(found("synthparser")).to eq([ "SynthParserKit" ])
      expect(found("cache")).to be_empty
      expect(found("synth_ca")).to eq([ "synth_cache" ])
      expect(found("ui")).to be_empty
    end

    it "keeps to the scope and the limit" do
      scope = MemoryEntity.where(id: entities["Synth Service for Orders"].id)
      expect(found("order", scope: scope)).to eq([ "Synth Service for Orders" ])
      expect(described_class.new.search("synth", limit: 2).size).to eq(2)
    end

    it "runs one fixed SQL text, the boolean string bound into it, for any input; none when no word is left" do
      shapes = FULLTEXT_HOSTILE_INPUTS.filter_map do |label, text|
        statements = []
        callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("AGAINST") }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          expect { described_class.new.search(text, limit: 20) }.not_to raise_error, label
        end
        against = described_class.boolean_query(text)
        expect(statements.size).to eq(against ? 1 : 0), label
        next unless against

        quoted = MemoryEntity.connection.quote(against)
        expect(statements.first.scan(quoted).size).to eq(2), label # the WHERE and the ORDER BY
        statements.first.gsub(quoted, "?")
      end

      expect(shapes.uniq).to eq([ "SELECT `memory_entities`.`id` FROM `memory_entities` WHERE " \
                                  "MATCH(memory_entities.name, memory_entities.aliases) AGAINST(? IN BOOLEAN MODE) " \
                                  "ORDER BY MATCH(memory_entities.name, memory_entities.aliases) AGAINST(? IN BOOLEAN MODE) DESC, " \
                                  "`memory_entities`.`id` ASC LIMIT 20" ])
    end

    it "answers nothing, and logs, when the query fails" do
      allow(MemoryEntity).to receive(:where).and_call_original
      allow(MemoryEntity).to receive(:where).with(an_instance_of(Arel::Nodes::BoundSqlLiteral))
                                            .and_raise(ActiveRecord::StatementInvalid, "no FULLTEXT index")
      expect(Rails.logger).to receive(:error).with(/FulltextSearchStrategy: no FULLTEXT index/)

      expect(described_class.new.search("order", limit: 5)).to eq([])
    end

    it "lets a timeout through, like the other channels" do
      allow(MemoryEntity).to receive(:where).and_call_original
      allow(MemoryEntity).to receive(:where).with(an_instance_of(Arel::Nodes::BoundSqlLiteral)).and_raise(Timeout::Error)

      expect { described_class.new.search("order", limit: 5) }.to raise_error(Timeout::Error)
    end
  end
end
