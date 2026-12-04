# frozen_string_literal: true

# The `embedding` column (a `vector(768)`, 3 KB a row) stays out of every default load (1.98.0, step 4
# of docs/plans/done/mariadb-vector-search-plan.md): the column is in `ignored_columns`, so `find`,
# `where(...).to_a`, `find_each`, associations and preloads select every column but it. The few
# places that need the vector read it explicitly:
#
#   MemoryEntity.stored_vector(entity.id)              # => [0.0123, -0.0456, ...] (768 floats)
#   MemoryEntity.where(id: ids).pluck(:id, :embedding) # => [[1, "<3,072 bytes>"], ...]
#
# A reader that forgets fails loudly instead of reading nil: `record.embedding` raises NoMethodError,
# and `record[:embedding]` / `record.read_attribute(:embedding)` raise
# ActiveModel::MissingAttributeError, unless the query selected the column itself
# (`select("memory_entities.*", ...)`). `MemoryEntity.new(embedding: ...)` raises
# ActiveModel::UnknownAttributeError.
#
# Writes don't change: the vector is only ever written by raw UPDATEs (EmbeddingService#store_vector,
# ChangeSetUndo::Merge#restore_source). An INSERT now leaves the column out, so the row takes the
# column's default, the zero vector (NULL on an install without the VECTOR KEYs), or, on an install
# whose column has no default (created before db/structure.sql gave it one), the BEFORE INSERT trigger
# fills it; it used to send NULL for that trigger to replace with the same zero vector.
#
# Included by MemoryEntity and MemoryObservation.
module EmbeddingColumn
  extend ActiveSupport::Concern

  COLUMN = "embedding"

  included do
    self.ignored_columns += [ COLUMN ]
  end

  class_methods do
    # @param id [Integer] a row id
    # @return [Array<Float>, nil] the row's stored vector, unpacked from its float32 bytes; nil when
    #   there is no such row or it holds NULL. A row nobody has embedded yet holds the zero vector (NULL
    #   on an install without the VECTOR KEYs), so check `embedded_at` first.
    def stored_vector(id)
      where(id: id).pick(arel_table[COLUMN])&.unpack("e*")
    end
  end

  # @param attr_name [String, Symbol]
  # @return [Object] the attribute's value, as ActiveRecord reads it
  # @raise [ActiveModel::MissingAttributeError] for `embedding` when the query that loaded this record
  #   didn't select it (every default load)
  def read_attribute(attr_name, &)
    if attr_name.to_s == COLUMN && !has_attribute?(COLUMN)
      raise ActiveModel::MissingAttributeError,
            "#{self.class.name}##{COLUMN} isn't loaded: default selects leave the vector out (see EmbeddingColumn); " \
            "read it with #{self.class.name}.stored_vector(id) or pluck(:#{COLUMN})"
    end

    super
  end
end
