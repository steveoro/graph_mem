# frozen_string_literal: true

module SqlExport
  # The fixed part of a graph_mem-sql script, one directory per format version under
  # lib/graph_mem/sql_exchange/ (v1: the plan's sections 1-8 as numbered files; v2, 1.97.0: v1 plus
  # the relation lifecycle; v3, 1.101.1: v2 plus the topic labels and the "fixed by" links). A script is
  # the header, then #before_data (session, lock, transaction, staging tables), the staging INSERTs (the
  # only part that varies), then #after_data (guards, merge, checks, record, report, COMMIT). Both sides
  # use it: SqlExport::Writer writes the current version, SqlImport::Validator requires the fixed part
  # (#after_data?), and SqlImport::Executor runs this app's copy of its statements, so the ceiling an
  # import checks is always this app's MAX_SCHEMA.
  #
  #   template = SqlExport::Template.new(3)
  #   template.before_data              # => "-- Everything in this file but the staging INSERTs ...\nSET NAMES utf8mb4;\n..."
  #   template.columns("gm_stage_refs") # => %w[sk project_name name entity_type]
  #   template.statements(:merge).first # => "INSERT INTO gm_map_entities (sk, is_ref, scope_id) SELECT ..."
  class Template
    ROOT = Rails.root.join("lib/graph_mem/sql_exchange")
    # The format each version writes, and the newest schema (schema_migrations version) it supports.
    # A migration that touches memory_entities, memory_observations or memory_relations (an index-only
    # one aside) adds a new version directory, and so does a script that starts carrying another table
    # (v3's label tables); any other migration moves the max_schema of every version that still imports,
    # v2 on (a spec fails until one of the two is done). A released version's files never change. v1 stays
    # frozen: a 1.97 target is past its ceiling, so its own guard refuses a v1 script with "upgrade
    # graph_mem on the source machine".
    # v2 moved from 20261201120000 (1.97.0) to 20261204120000 in 1.98.0 (the facts' FULLTEXT index, index only), then to
    # 20261208120100 in R3-2 (relation_verbs and the mappings' description, no graph table), then to
    # 20261209120000 in R3-3b (activity_marks, the idle trigger's stamps, no graph table), then to 20261221120000 in
    # R4-1a (the topic labels' five tables, no graph table). v3 (R4-1c) starts there: it needed no migration. Both
    # moved to 20261222120000 in R4-3a (topic_summaries, no graph table; summaries never travel), then to 20261224120000
    # in 1.103.0 (entity_reads, no graph table; read counts never travel) and to 20261224190000 in 1.104.0 (saved_searches,
    # the operator's own; no graph table).
    MAX_SCHEMA = { 1 => "20261124120000", 2 => "20261224190000", 3 => "20261224190000" }.freeze
    CURRENT_VERSION = MAX_SCHEMA.keys.max
    # From this version on the validator doesn't compare the ceiling a script carries (#after_data?): the
    # import runs this app's template, so moving max_schema doesn't invalidate the scripts made before.
    CEILING_MASKED_FROM = 2
    CEILING_MARK = "\0max_schema\0"
    SCHEMA_VERSION = "(\\d{14})" # a schema_migrations version, captured: the later ceilings repeat it
    private_constant :CEILING_MARK, :SCHEMA_VERSION
    # Never NO_BACKSLASH_ESCAPES: the writer quotes with connection.quote (backslash escapes), and the
    # validator reads quoted strings by the same rule.
    SQL_MODE = "STRICT_TRANS_TABLES,STRICT_ALL_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_ZERO_DATE,NO_ZERO_IN_DATE,NO_ENGINE_SUBSTITUTION"
    V1_COLUMNS = {
      "gm_stage_meta" => %w[k v],
      "gm_stage_entities" => %w[sk root_sk name entity_type aliases description created_at updated_at],
      "gm_stage_aliases" => %w[sk pos alias],
      "gm_stage_refs" => %w[sk project_name name entity_type],
      "gm_stage_observations" => %w[sk entity_sk content confidence source valid_from valid_until tags status obsoleted_at
                                    obsolescence_reason perspective superseded_by_sk outdated_by_sk created_at updated_at],
      "gm_stage_relations" => %w[sk from_sk to_sk relation_type weight confidence properties created_at updated_at]
    }.freeze
    V2_COLUMNS = V1_COLUMNS.merge("gm_stage_relations" => %w[sk from_sk to_sk relation_type weight confidence properties status ended_at
                                                             ended_reason valid_from valid_until superseded_by_sk created_at updated_at]).freeze
    # Per format version, the staging tables the data part may insert into, in the order the writer
    # writes them, with the exact column list of their INSERTs.
    COLUMNS_BY_VERSION = {
      1 => V1_COLUMNS,
      2 => V2_COLUMNS,
      3 => V2_COLUMNS.merge("gm_stage_labels" => %w[sk label_key label label_group],
                            "gm_stage_label_assignments" => %w[label_sk entity_sk observation_sk source created_at],
                            "gm_stage_fact_resolutions" => %w[issue_observation_sk fix_observation_sk source created_at]).freeze
    }.freeze
    # The current version's tables (what the writer writes: one export progress step each).
    COLUMNS = COLUMNS_BY_VERSION.fetch(CURRENT_VERSION)
    BEFORE_DATA = %w[01_preamble].freeze
    GUARDS = %w[02_guards].freeze
    MERGE = {
      1 => %w[03_entities 04_observations 05_relations 06_checks 07_record 08_report],
      2 => %w[03_entities 04_observations 05_relations 06_checks 07_record 08_report],
      3 => %w[03_entities 04_observations 05_relations 06_labels 07_checks 08_record 09_report]
    }.freeze
    # Statements a hand run needs and the app does itself (SqlImport::Executor): it holds the lock
    # through ProjectMembership.with_membership_lock and wraps the run in its own transaction.
    CLIENT_ONLY = [ /\ASTART TRANSACTION\z/, /\ACOMMIT\z/, /\ASET @gm_lock = GET_LOCK\(/ ].freeze

    # @param version [Integer]
    # @return [Boolean] whether this app has the template of that format version
    def self.known?(version) = MAX_SCHEMA.key?(version)

    # The relation type a script carries: MemoryRelation.canonical_relation_type, followed until stable
    # (RelationTypeSweep.target_type), except that a variant mapping to `part_of` that SQL doesn't read
    # as `part_of` ("child_of") keeps its spelling, as RelationTypeSweep never writes a part_of edge
    # either: the target's next sweep queues it for review.
    #
    # @param stored [String]
    # @return [String]
    def self.relation_type(stored)
      target = RelationTypeSweep.target_type(stored)
      return stored if target.blank? || (RelationTypeSweep.part_of?(target) && !MemoryRelation.reads_as_part_of?(stored))

      target
    end

    attr_reader :version

    # @param version [Integer] a known format version
    # @raise [ArgumentError] for a version this app has no template for
    def initialize(version = CURRENT_VERSION)
      raise ArgumentError, "graph_mem-sql v#{version} is not known here" unless self.class.known?(version)

      @version = version
    end

    # @return [String] the newest schema this version supports
    def max_schema = MAX_SCHEMA.fetch(version)

    # @return [String] the fixed text before the staging INSERTs
    def before_data = @before_data ||= render(BEFORE_DATA)

    # @return [String] the fixed text after the staging INSERTs
    def after_data = @after_data ||= render(GUARDS + merge)

    # @param table [String] a staging table
    # @return [Array<String>, nil] its INSERT column list in this version, nil for any other table
    def columns(table) = COLUMNS_BY_VERSION.fetch(version)[table]

    # Whether `text` is this version's fixed text after the staging INSERTs. Up to v1, byte for byte. From
    # CEILING_MASKED_FROM on, byte for byte but for the max_schema ceiling, which may be any schema version
    # (the same one in each place): the script's own ceiling is the exporting app's, and the import never
    # runs it (SqlImport::Executor runs this app's #statements, rendered with this app's MAX_SCHEMA).
    #
    # @param text [String] the end of a script's body, #after_data's length
    # @return [Boolean]
    def after_data?(text)
      return text == after_data if version < CEILING_MASKED_FROM

      after_data_pattern.match?(text.b)
    end

    # @param part [Symbol] :before_data, :guards or :merge
    # @return [Array<String>] the part's statements, without delimiters (GraphMem::SqlStatements)
    def statements(part)
      @statements ||= {}
      @statements[part] ||= GraphMem::SqlStatements.split(render({ before_data: BEFORE_DATA, guards: GUARDS, merge: merge }.fetch(part)))
    end

    # @param statement [String]
    # @return [Boolean] a statement the app replaces with its own lock and transaction
    def client_only?(statement) = CLIENT_ONLY.any? { |pattern| statement.match?(pattern) }

    # @return [String] the DROP TEMPORARY TABLE statement of every gm_ table the script creates
    def drop_statement = statements(:before_data).find { |statement| statement.start_with?("DROP TEMPORARY TABLE") }

    private

    def merge = MERGE.fetch(version)

    def render(names, ceiling: max_schema)
      values = { "format" => version.to_s, "max_schema" => ceiling, "sql_mode" => SQL_MODE, "lock_prefix" => ProjectMembership::LOCK_NAME_PREFIX }
      names.map { |name| ROOT.join("v#{version}", "#{name}.sql").read }.join.gsub(/\{\{(\w+)\}\}/) { values.fetch(Regexp.last_match(1)) }
    end

    # #after_data as a pattern (binary): the text escaped, the first ceiling any 14-digit schema version,
    # each later one the same.
    def after_data_pattern
      @after_data_pattern ||= begin
        first, *rest = render(GUARDS + merge, ceiling: CEILING_MARK).b.split(CEILING_MARK.b, -1).map { |part| Regexp.escape(part) }
        raise ArgumentError, "graph_mem-sql v#{version} has no {{max_schema}} to mask" if rest.empty?

        Regexp.new("\\A#{first}#{SCHEMA_VERSION}#{rest.join('\\1')}\\z".b)
      end
    end
  end
end
