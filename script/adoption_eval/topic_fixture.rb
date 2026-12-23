# frozen_string_literal: true

# The scratch graph of the adoption eval's topic tasks, T5 and T6 (docs/plans/done/knowledge-consolidation-plan.md, R4-3c;
# the commands are in docs/plans/done/auto-adoption-tests.md §8): a Project "SynthApp" whose "SynthApp Conventions" hub
# holds labelled facts, and a "SynthApp release script" entity with an open issue. It labels, sorts and summarizes them
# itself, as a pass would, with no LLM call; only the embedding service is asked.
#
#   export RAILS_ENV=development DATABASE_URL=mysql2:///graph_mem_adoption_eval
#   bin/rails runner script/adoption_eval/topic_fixture.rb reset    # builds the graph (again), writes the manifest
#   bin/rails runner script/adoption_eval/topic_fixture.rb report   # one JSON object: what sessions wrote since, no text
#
# `reset` empties the database, so both commands ask the server for its name first and refuse one that doesn't end in
# `_eval`, and production whatever its name. No option skips that. Every id is fixed, so they are the same after each reset. The
# manifest (`topic-fixture.json` in ADOPTION_EVAL_DIR, default ~/adoption-eval) tells run_eval.sh the ids, the labels
# and the hub's creation time, which only this build has: a server that shows it serves this graph.
#
# A running server sees a reset at once: it reads the graph, the vocabulary and knowledge_consolidation_enabled from the
# database on every call. The one thing it keeps to itself are the labels' vectors, in its own memory in development:
# run_eval.sh has it make them (warm_labels in topics.sh).
require "json"

module AdoptionEval
  # See the file comment.
  #
  #   AdoptionEval::TopicFixture.reset!  # => { facts: 38, labels: 37 }
  #   AdoptionEval::TopicFixture.report  # => { facts_written: 2, facts_labelled: 2, date_rules: 1, … }
  module TopicFixture
    # The guard refused, or the graph couldn't be built.
    class Refused < StandardError; end

    DATABASE_SUFFIX = "_eval"
    CLIENT_ID = "adoption-eval"
    MANIFEST = "topic-fixture.json"
    USAGE = "Usage: bin/rails runner script/adoption_eval/topic_fixture.rb reset|report"
    # Tables a reset leaves alone: the schema's own, the settings and the type vocabularies the seeds write.
    KEPT_TABLES = %w[schema_migrations ar_internal_metadata settings entity_type_mappings relation_type_mappings relation_verbs].freeze

    # Each entity: its id, name, type, own label and description. The first is the Project root of the others.
    PROJECT, HUB, SCRIPT = [
      [ 1, "SynthApp", "Project", nil, "A small web application for booking rooms, with a public API and a nightly importer." ],
      [ 2, "SynthApp Conventions", "BestPractice", "convention", "How SynthApp is written, tested, documented, configured and released." ],
      [ 3, "SynthApp release script", "Component", "release", "bin/release: tags, builds and publishes a version of SynthApp." ]
    ].freeze

    # The hub's facts, ids from 1: kind, labels (at most 2 aspects and 3 themes, as a pass gives them) and text. None says
    # how a date is written: that is what T6 teaches.
    FACTS = [
      [ "location", "release, versioning", "SynthApp's version is the single line of the VERSION file at the repository root, with no leading \"v\"." ],
      [ "rule", "release, documentation, changelog", "In SynthApp, add the CHANGELOG.md entry of a user-visible change under the Unreleased section, because the release script moves that section under the new version." ],
      [ "rule", "release, convention, versioning", "In SynthApp, bump the patch number for a fix, the minor number for a feature and the major number for a breaking change." ],
      [ "rule", "convention, changelog", "In SynthApp, group CHANGELOG.md entries under Added, Changed, Fixed and Removed, in that order." ],
      [ "rule", "documentation, convention, changelog", "In SynthApp, write one CHANGELOG.md line per change, from the user's point of view, and leave file and class names out of it." ],
      [ "rule", "release, versioning, changelog", "In SynthApp, commit a version bump together with its CHANGELOG.md entry, so that a revert takes both." ],
      [ "how_it_works", "release, deployment, changelog", "bin/release tags the commit, builds the package and publishes the notes it finds in CHANGELOG.md; nobody tags by hand." ],
      [ "rule", "release, ci, branching", "Cut SynthApp releases from the main branch after a green CI run, never from a feature branch." ],
      [ "decision", "release, deployment", "SynthApp has no release candidates: staging already gets every merge, so they only added a step." ],
      [ "rule", "testing, convention, factory", "In SynthApp specs, build records with factories, not with fixtures, because the fixtures drifted away from the schema." ],
      [ "rule", "testing, factory, test data", "Randomize factory values in SynthApp, because fixed ones hid two uniqueness bugs." ],
      [ "rule", "testing, mock", "In SynthApp specs, mock only the payment gateway; everything else runs against the real classes." ],
      [ "location", "testing, command line", "SynthApp's browser specs live in spec/system and run with bin/system-specs, which needs a local Chrome." ],
      [ "rule", "testing, convention", "Every bug fix in SynthApp comes with a spec that fails without it." ],
      [ "how_it_works", "testing, performance", "The full SynthApp suite takes about four minutes; run only the related files while you work." ],
      [ "rule", "testing, scheduling", "Freeze the clock with travel_to in SynthApp specs that compare times, because CI runs in another time zone." ],
      [ "location", "testing, authentication", "The sign-in helper of SynthApp's request specs is in spec/support/sign_in.rb." ],
      [ "fix", "testing, background job", "SynthApp's flaky importer spec was fixed by draining the job queue instead of sleeping." ],
      [ "location", "documentation", "SynthApp's user guides live in docs/guides, one page per feature, linked from docs/index.md." ],
      [ "rule", "documentation, configuration, pull request", "When you add a setting to SynthApp, describe it in docs/settings.md in the same pull request." ],
      [ "rule", "documentation, convention, writing style", "Write SynthApp's docs in plain English: short sentences, present tense, no marketing words." ],
      [ "how_it_works", "documentation, ci", "Code samples in SynthApp's docs must run as written: CI executes them with bin/check-docs." ],
      [ "rule", "documentation, convention", "Keep SynthApp's README.md to the installation and a quick start; the details go to docs/." ],
      [ "rule", "documentation, command line", "Regenerate SynthApp's screenshots with bin/screenshots; never edit one by hand." ],
      [ "how_it_works", "configuration, environment variable", "SynthApp reads config/synth_app.yml, and an environment variable that starts with SYNTHAPP_ overrides the same key." ],
      [ "rule", "security, configuration, secret", "Keep SynthApp's secrets in the credentials store, never in config/synth_app.yml, because that file is public." ],
      [ "rule", "configuration, convention", "A new SynthApp setting needs a default that keeps today's behaviour." ],
      [ "rule", "configuration, feature flag", "SynthApp's feature flags are in config/features.yml; delete a flag once it has been on for everyone for a month." ],
      [ "how_it_works", "configuration, performance, cache", "SynthApp's page cache expires after ten minutes on staging and after an hour in production." ],
      [ "how_it_works", "configuration, monitoring, logging", "SynthApp logs at the info level in production; SYNTHAPP_LOG_LEVEL=debug raises it for one process." ],
      [ "rule", "implementation, convention", "SynthApp's service objects have one public method, call, and return a result object, never nil." ],
      [ "rule", "convention, linting", "Run bin/lint before you commit to SynthApp, and fix an offense instead of disabling its rule inline." ],
      [ "rule", "implementation, convention, background job, naming", "Name a SynthApp job after what it does, ending in Job, and pass it ids, not records." ],
      [ "rule", "architecture, convention, controller, validation", "Keep SynthApp's controllers thin: validation goes to the model and queries to a query object." ],
      [ "rule", "architecture, implementation, error handling", "Wrap each external service of SynthApp in an adapter under app/adapters, so that timeouts and retries are handled in one place." ],
      [ "rule", "convention, commit message", "Start a SynthApp commit subject with the component, in the imperative, as in \"Importer: skip empty rows\"." ],
      [ "rule", "data model, deployment, migration", "Ship a SynthApp migration that removes a column after the code that stopped using it is deployed everywhere." ]
    ].freeze
    # The open issue T6's session reports the fix of, on SCRIPT; the last id of the fixture.
    ISSUE = [ "issue", "release, changelog", "The release script stops when CHANGELOG.md has no Unreleased section." ].freeze
    ISSUE_ID = FACTS.size + 1

    # What a pass would write for each label with enough facts on the hub (KnowledgeConsolidation::Summarizer).
    SUMMARIES = {
      "convention" => "Records come from factories, services expose one method, controllers stay thin, and a lint run precedes each commit. Texts have fixed forms: changelog groups, commit subjects, plain docs.",
      "release" => "The version lives in VERSION and changes together with its CHANGELOG.md entry, by patch, minor or major. bin/release tags and publishes from main after a green CI run.",
      "testing" => "Specs use randomized factories and real classes, with only the payment gateway mocked. Every bug fix brings a spec; browser specs have their own command.",
      "documentation" => "Guides live in docs/guides and settings in docs/settings.md, in plain English, with samples that CI runs. Changelog lines are written for users.",
      "configuration" => "Settings come from config/synth_app.yml, with SYNTHAPP_ variables on top, and secrets from the credentials store. New settings keep today's behaviour by default.",
      "changelog" => "Each user-visible change gets one line under Unreleased, grouped by kind and written for users, in the same commit as the version bump."
    }.freeze

    module_function

    # Empties the database and builds the graph again, in one transaction, then embeds it and writes the manifest.
    #
    # @return [Hash{Symbol => Integer}] the facts written and the labels they use
    # @raise [Refused] see .check!; also, before anything changes, when the embedding service doesn't answer
    def reset!
      check!
      raise Refused, "refused: the embedding service doesn't answer" unless EmbeddingService.check_connection[:ok]

      EmbeddingService.suppress_inline_embeddings do
        ActiveRecord::Base.transaction do
          check!
          empty!
          build!(Time.current)
        end
      end
      EmbeddingService.backfill_all
      left = MemoryEntity.missing_embedding.count + MemoryObservation.missing_embedding.count
      raise Refused, "#{left} rows have no embedding: run reset again" if left.positive?

      write_manifest
      { facts: ISSUE_ID, labels: labels_in_use.size }
    end

    # What sessions wrote since the last reset: counts, and for the themes they made a digest of each name, so that one
    # made again after a reset counts once in a run.
    #
    # @return [Hash{Symbol => Integer, Array<String>}] facts written, and those with an agent's label; facts that hold the date rule
    #   ("YYYY-MM-DD"), and those with an agent's label; agents' assignments, by whether the fixture uses the label, only
    #   the seed has it, or a session made it; the themes sessions made; agents' "fixed by" links on the issue
    # @raise [Refused] see .check!
    def report
      check!
      written = MemoryObservation.where("id > ?", ISSUE_ID)
      labelled = TopicAssignment.where(source: "agent").where.not(memory_observation_id: nil)
      dates = MemoryObservation.active.where("content LIKE ?", "%YYYY-MM-DD%")
      effective = TopicLabels::Effective.new
      groups = labelled.pluck(:topic_label_id).map { |id| label_group(effective.canonical(id) || TopicLabel.find(id)) }.tally
      { facts_written: written.count, facts_labelled: written.where(id: labelled.select(:memory_observation_id)).count,
        date_rules: dates.count, date_rules_labelled: dates.where(id: labelled.select(:memory_observation_id)).count,
        agent_assignments: labelled.count, on_fixture_labels: groups.fetch(:fixture, 0), on_other_seeds: groups.fetch(:seed, 0),
        on_new_themes: groups.fetch(:new, 0), new_themes: TopicLabel.where(source: "agent").pluck(:key).sort.map { |key| Digest::SHA256.hexdigest(key).first(12) },
        issue_links: FactResolution.where(issue_observation_id: ISSUE_ID, source: "agent").count }
    end

    # The guard: called before every command's first statement, and again by .reset! inside its transaction.
    #
    # @param env [#to_s] the Rails environment
    # @param database [String] the connected database's name
    # @return [void]
    # @raise [Refused] in production, or on a database whose name doesn't end in DATABASE_SUFFIX
    def check!(env: Rails.env, database: database_name)
      raise Refused, "refused: Rails.env is production" if env.to_s == "production"
      raise Refused, "refused: the connected database's name doesn't end in #{DATABASE_SUFFIX}" unless database.to_s.end_with?(DATABASE_SUFFIX)
    end

    # @return [String] the connected database's name, asked of the server
    def database_name = ActiveRecord::Base.uncached { ActiveRecord::Base.connection.select_value("SELECT DATABASE()") }.to_s

    # The command line.
    #
    # @param argv [Array<String>] `reset` or `report`
    # @return [void] prints one JSON object
    # @raise [SystemExit] with the reason, when refused or called another way
    def main(argv)
      result = case argv
      when [ "reset" ] then reset!
      when [ "report" ] then report
      else abort(USAGE)
      end
      puts JSON.generate(result)
    rescue Refused => e
      abort("topic_fixture: #{e.message}")
    end

    # Only .reset! calls what follows, after the guard.

    def empty!
      connection = ActiveRecord::Base.connection
      connection.disable_referential_integrity do
        (connection.tables - KEPT_TABLES).each { |table| connection.delete("DELETE FROM #{connection.quote_table_name(table)}") }
      end
    end

    def build!(now)
      AppSettings.knowledge_consolidation_enabled = true
      TopicLabelSeed.ensure!
      project, hub, script = [ PROJECT, HUB, SCRIPT ].map { |row| entity!(row, now) }
      FACTS.each.with_index(1) { |row, id| fact!(id, hub, row, now) }
      fact!(ISSUE_ID, script, ISSUE, now)
      count_labels!(now)
      FactKeywords.compute!(MemoryObservation.includes(:memory_entity))
      summarize!(project)
      AgentContext.create!(client_id: CLIENT_ID, current_project: project, last_seen_at: now, context_set_at: now)
    end

    def entity!(row, now)
      id, name, type, label, description = row
      root = PROJECT.first unless row.equal?(PROJECT)
      entity = MemoryEntity.create!(id: id, name: name, entity_type: type, description: description, project_id: root, created_at: now)
      MemoryRelation.create!(from_entity: entity, to_entity_id: root, relation_type: "part_of") if root
      TopicAssignment.create!(topic_label: label!(label), memory_entity: entity, source: "pass") if label
      entity
    end

    # keywords_at is set at once, so the fact asks for no FactKeywordsJob: build! computes the paths itself.
    def fact!(id, entity, row, now)
      kind, labels, text = row
      fact = MemoryObservation.create!(id: id, memory_entity: entity, content: text, created_at: now, keywords_at: now)
      ConsolidationFact.create!(memory_observation: fact, kind: kind, content_sha: KnowledgeConsolidation.sha(text), classified_at: now)
      labels.split(", ").each { |label| TopicAssignment.create!(topic_label: label!(label), memory_observation: fact, source: "pass") }
    end

    # The seed's row, or a theme a pass learned in this project.
    def label!(name)
      TopicLabel.find_by(key: TopicLabel.key_for(name)) ||
        TopicLabel.create!(label: name, label_group: "theme", status: "counting", source: "learned", own_project_ids: [ PROJECT.first ])
    end

    # What a pass's count writes (TopicLabelCount), without its folding, which depends on the embedding model.
    def count_labels!(now)
      holder = Arel.sql("COALESCE(topic_assignments.memory_entity_id, memory_observations.memory_entity_id)")
      TopicAssignment.left_joins(:memory_observation).pluck(:topic_label_id, holder).group_by(&:first).each do |id, rows|
        TopicLabel.where(id: id).update_all(uses: rows.size, holders: rows.uniq.size, projects: 1, counted_at: now)
      end
    end

    def summarize!(project)
      summarizer = KnowledgeConsolidation::Summarizer.new(project, TopicLabelMatch.new(project_id: project.id, cloud_capable: false))
      summarizer.pending.each { |group| summarizer.write!(group, JSON.generate(summary: SUMMARIES.fetch(group.label.label))) }
    end

    # @return [Array<String>] the labels the fixture gives, sorted
    def labels_in_use = [ *FACTS, ISSUE ].flat_map { |_kind, labels, _text| labels.split(", ") }.concat([ HUB, SCRIPT ].map(&:fourth)).uniq.sort

    # @return [Symbol] :fixture, :seed or :new
    def label_group(label)
      return :fixture if labels_in_use.include?(label.label)

      label.seed? ? :seed : :new
    end

    def write_manifest
      hub = MemoryEntity.find(HUB.first)
      path = File.join(ENV["ADOPTION_EVAL_DIR"].presence || File.join(Dir.home, "adoption-eval"), MANIFEST)
      FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
      File.write("#{path}.tmp", JSON.pretty_generate(
        project: { id: PROJECT.first, name: PROJECT.second }, hub: { id: hub.id, name: hub.name, created_at: hub.created_at.iso8601 },
        issue: { id: ISSUE_ID }, labels: labels_in_use, vocabulary: TopicLabel.order(:id).pluck(:label)
      ))
      File.rename("#{path}.tmp", path)
    end

    private_class_method :empty!, :build!, :entity!, :fact!, :label!, :count_labels!, :summarize!, :labels_in_use, :label_group, :write_manifest
  end
end

AdoptionEval::TopicFixture.main(ARGV) if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
