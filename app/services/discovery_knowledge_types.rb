# frozen_string_literal: true

# The knowledge entity types (Dream State R3): the types of an entity that records work or
# knowledge, such as a Task, an Issue or a Step, rather than code. The list is the
# `discovery_knowledge_types` setting (Settings › Review policies), comma-separated, with
# DependencyLikeTypes' list handling: a type matches by its canonical type (EntityTypeMapping),
# case-insensitively, a Project never matches, and the Settings check is the same. Only the
# setting read differs.
#
#   types = DiscoveryKnowledgeTypes.current
#   types.match?("bug")       # => true (Issue)
#   types.match?("Service")   # => false
#   types.entity?(entity)     # => true for a non-Project entity of a listed type
#
# R3-1: a project scan's validation leaves the manual facts and the edges of such an entity alone,
# and never questions a usage edge into one (ProjectScanValidator::Scope). A blank list matches
# nothing, so validation checks every entity, as before.
class DiscoveryKnowledgeTypes < DependencyLikeTypes
  # @return [DiscoveryKnowledgeTypes] the setting's list, read now
  def self.current
    new(AppSettings.discovery_knowledge_types_list)
  end
end
