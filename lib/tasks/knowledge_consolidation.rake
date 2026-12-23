# frozen_string_literal: true

namespace :graph_mem do
  namespace :knowledge_consolidation do
    # Dream State R4-1a (docs/plans/done/knowledge-consolidation-plan.md item 8): the next pass asks again about an
    # entity and its facts, or a whole project for a Project root. Deletes state rows only: no label assignment or
    # "fixed by" link; the next pass replaces its own labels and keeps the operator's and agents'.
    desc "Relabel an entity and its facts (a Project root: the whole project) at the next pass: ENTITY_ID=<id>"
    task relabel: :environment do
      entity = MemoryEntity.find_by(id: ENV.fetch("ENTITY_ID", nil))
      abort "Usage: bin/rails graph_mem:knowledge_consolidation:relabel ENTITY_ID=<id> (no entity with that id)" unless entity

      deleted = KnowledgeConsolidation.relabel!(entity)
      puts "Relabel #{entity.name} (##{entity.id}): #{deleted[:facts]} fact and #{deleted[:entities]} entity state rows deleted; " \
           "the next pass asks again."
    end
  end
end
