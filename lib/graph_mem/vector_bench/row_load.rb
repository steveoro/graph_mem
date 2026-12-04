# frozen_string_literal: true

module GraphMem
  module VectorBench
    # What leaving the vector out of default loads saves (step 4 of
    # docs/plans/done/mariadb-vector-search-plan.md, 1.98.0, EmbeddingColumn). Each load runs twice on the
    # bench's rows: with every column, as 1.97.0 loaded them (for the length of the block the two models
    # don't ignore `embedding`), then with the default select, every column but the vector. Per load:
    # the time of each probe's run, and for one run the Ruby objects it allocates, the bytes Ruby mallocs
    # for them (GC off during the run) and the bytes MariaDB sends (`Bytes_sent`). (A heap-wide
    # `ObjectSpace.memsize_of_all` delta was tried first: the conservative GC kept the previous run's
    # rows alive from the machine stack often enough to cancel the vector out.)
    #
    # It first gives the entities of one synthetic type (a tenth) to a Project root it inserts, so
    # `where(project_id:)` reads a project's members.
    #
    #   RowLoad.new(ActiveRecord::Base.connection, probes: 20).call
    #   # => { project_entities: { rows: 1003, every_column: { ms: [...], objects:, malloced:, sent: }, default: {...} }, ... }
    class RowLoad
      MODELS = [ MemoryEntity, MemoryObservation ].freeze
      PROJECT_TYPE = Fixture::TYPES.first
      STAMP = "'2026-01-03 00:00:00.000000'"

      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] the scratch database's
      # @param probes [Integer] timed runs per load and select
      def initialize(connection, probes:)
        @connection = connection
        @probes = Integer(probes)
      end

      # @return [Hash{Symbol => Hash}] per load: `rows` (entities plus observations loaded) and, for
      #   `:every_column` and `:default`, `ms` (one per probe), `objects` (allocated), `malloced` and
      #   `sent` (bytes)
      def call
        loads.transform_values do |load|
          every_column = with_every_column { measure(load) }
          default = measure(load)
          { rows: default.delete(:rows), every_column: every_column.except(:rows), default: default }
        end
      end

      private

      def loads
        project_id = adopt_project!
        busiest = @connection.select_value("SELECT memory_entity_id FROM memory_observations GROUP BY memory_entity_id " \
                                           "ORDER BY COUNT(*) DESC, memory_entity_id LIMIT 1")
        {
          project_entities: -> { MemoryEntity.where(project_id: project_id).to_a },
          project_with_observations: -> { MemoryEntity.where(project_id: project_id).includes(:memory_observations).to_a },
          entity_with_observations: -> { [ MemoryEntity.includes(:memory_observations).find(busiest) ] },
          embedded_entities: -> { MemoryEntity.with_embedding.to_a }
        }
      end

      def adopt_project!
        project_id = @connection.insert("INSERT INTO memory_entities (name, entity_type, created_at, updated_at, memory_observations_count) " \
                                        "VALUES ('SynthProject', 'Project', #{STAMP}, #{STAMP}, 0)")
        @connection.update("UPDATE memory_entities SET project_id = #{Integer(project_id)} WHERE entity_type = #{@connection.quote(PROJECT_TYPE)}")
        project_id
      end

      # The models as 1.97.0 had them: no ignored column, so every default select reads the vector.
      def with_every_column
        MODELS.each { |model| reload_columns(model, model.ignored_columns - [ EmbeddingColumn::COLUMN ]) }
        yield
      ensure
        MODELS.each { |model| reload_columns(model, model.ignored_columns | [ EmbeddingColumn::COLUMN ]) }
      end

      def reload_columns(model, ignored)
        model.ignored_columns = ignored
        model.reset_column_information
      end

      def measure(load)
        rows = rows(load.call) # also the warm-up
        ms = Array.new(@probes) { timed(&load) }
        objects, malloced = allocations(&load)
        { ms: ms, objects: objects, malloced: malloced, sent: bytes_sent(&load), rows: rows }
      end

      def timed
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        yield
        (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
      end

      # The objects one load allocates and the bytes Ruby mallocs for them, with the GC off for the load so
      # nothing is freed in between (a string longer than its object slot, such as the 3 KB vector, is
      # malloc'd; shorter ones live in the slot).
      def allocations
        GC.start
        was_disabled = GC.disable
        objects = GC.stat(:total_allocated_objects)
        malloced = GC.stat(:malloc_increase_bytes)
        yield
        [ GC.stat(:total_allocated_objects) - objects, GC.stat(:malloc_increase_bytes) - malloced ]
      ensure
        GC.enable unless was_disabled
      end

      # The server's count includes the reply to the first SHOW STATUS, measured once and taken off.
      def bytes_sent
        @status_reply ||= begin
          first = server_bytes_sent
          server_bytes_sent - first
        end
        before = server_bytes_sent
        yield
        server_bytes_sent - before - @status_reply
      end

      def server_bytes_sent = @connection.select_rows("SHOW SESSION STATUS LIKE 'Bytes_sent'").first.last.to_i

      def rows(entities)
        entities.sum { |entity| 1 + (entity.association(:memory_observations).loaded? ? entity.memory_observations.size : 0) }
      end
    end
  end
end
