# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The checks made before anything else, and the read-only wrapper around the whole run.
  #
  #   Guard.check!(env: Rails.env, database: Guard.database_name, measure_dir: dir, repo_root: Rails.root)
  #   Guard.read_only { runner.call } # writes raise ActiveRecord::ReadOnlyError, and everything is rolled back
  module Guard
    # The copy's database name must end with it (a backup restored into a scratch database).
    COPY_SUFFIX = "_r4copy"

    module_function

    # @param env [#to_s] the Rails environment
    # @param database [String] the connected database's name
    # @param measure_dir [String] where the cache and the samples go
    # @param repo_root [#to_s] this checkout
    # @return [void]
    # @raise [Refused] in production, on a database whose name doesn't end in COPY_SUFFIX, or with a
    #   MEASURE_DIR inside the repository or any git work tree
    def check!(env:, database:, measure_dir:, repo_root:)
      raise Refused, "refused: Rails.env is production" if env.to_s == "production"
      raise Refused, "refused: the connected database's name doesn't end in #{COPY_SUFFIX}" unless database.to_s.end_with?(COPY_SUFFIX)
      raise Refused, "refused: MEASURE_DIR must be outside the repository" if inside_repository?(measure_dir, repo_root)
    end

    # @return [String] the connected database's name
    def database_name
      ActiveRecord::Base.connection.current_database.to_s
    end

    # @param dir [String] a folder, existing or not
    # @param repo_root [#to_s]
    # @return [Boolean] true when the folder is the repository, inside it, or inside any git work tree
    #   (a folder holding `.git` among its ancestors: the main checkout of a worktree included)
    def inside_repository?(dir, repo_root)
      target = resolve(dir)
      roots = [ resolve(repo_root.to_s) ] + git_roots(target)
      roots.any? { |root| target == root || target.start_with?(root.end_with?(File::SEPARATOR) ? root : root + File::SEPARATOR) }
    end

    # Runs the block with writes refused (ActiveRecord::Base.while_preventing_writes) inside a
    # transaction that is always rolled back: two belts, though the run makes no create, update or
    # delete call at all.
    #
    # @yieldreturn [Object]
    # @return [Object] the block's value
    def read_only
      result = nil
      ActiveRecord::Base.while_preventing_writes do
        ActiveRecord::Base.transaction(requires_new: true) do
          result = yield
          raise ActiveRecord::Rollback
        end
      end
      result
    end

    # @return [String] the path with its nearest existing ancestor resolved (File.realpath), so a
    #   link can't hide where a folder that doesn't exist yet would be created
    def resolve(path)
      path = File.expand_path(path.to_s)
      missing = []
      until File.exist?(path)
        missing.unshift(File.basename(path))
        path = File.dirname(path)
      end
      File.join(File.realpath(path), *missing)
    end

    def git_roots(target)
      roots = []
      path = target
      loop do
        roots << path if File.exist?(File.join(path, ".git"))
        parent = File.dirname(path)
        break if parent == path

        path = parent
      end
      roots
    end
    private_class_method :resolve, :git_roots
  end
end
