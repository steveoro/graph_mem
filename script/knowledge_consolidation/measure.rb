# frozen_string_literal: true

# R4-0, the measuring run for labels of the knowledge consolidation plan
# (docs/plans/done/knowledge-consolidation-plan.md, "R4-0: the measuring run for labels"): Level 0 (labels
# and a kind per fact) and the entity labels as a dry run in memory, on a copy of production restored
# into a scratch database whose name ends in `_r4copy`. It aborts in production and on any other
# database, writes nothing to the database (writes refused, and a transaction always rolled back), and
# prints counts only; the samples and the labels go to files in MEASURE_DIR, outside the repository.
#
#   MEASURE_DIR=<scratch folder> bin/rails runner script/knowledge_consolidation/measure.rb --max-calls 400 \
#     --production-cloud-off <ids> --example-row <id>
#   bin/rails runner script/knowledge_consolidation/measure.rb --dry-llm
#   bin/rails runner script/knowledge_consolidation/measure.rb --help
#
# LLM calls go through Llm::Router.client(:judge) (`:consolidation` comes with R4-1a), so the copy's
# chain, cloud gate and anonymizer apply; label vectors come from the copy's embedding endpoint
# (EmbeddingService). Both are cached in MEASURE_DIR, so a rerun doesn't ask twice. Each LLM request
# waits `--timeout SECONDS` (30 to 600, default 300: a batch of 20 facts often takes the cloud CLI
# about the 120 s summary timeout); the timeout isn't part of the cache key, so a rerun with a longer
# one still reads the answers already cached.
abort("Run it with bin/rails runner.") unless defined?(Rails)

require_relative "cli"

exit KnowledgeConsolidationMeasure::CLI.run(ARGV)
