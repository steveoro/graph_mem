# frozen_string_literal: true

# Step 2 of docs/plans/mariadb-vector-search-plan.md (the ANN path, deferred on 2026-12-02): a
# read-only check of the HNSW index's recall on this database's own vectors, so an operator can
# decide on an ANN search mode with real data. Prints counts only (GraphMem::VectorRecall).
# See docs/operator/embeddings.md ("Check the index's recall").
namespace :graph_mem do
  desc "Read-only: recall@10 of the HNSW index against exact search on this database's vectors, counts only (PROBES=50 SEED=1 K=100[,160,...])"
  task vector_recall: :environment do
    puts GraphMem::VectorRecall.new(GraphMem::VectorRecall::Options.from_env(ENV)).call
  rescue GraphMem::VectorRecall::Refused, ArgumentError => e
    abort "graph_mem:vector_recall: #{e.message}"
  end
end
