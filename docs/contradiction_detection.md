# Contradiction Detection

GraphMem can flag candidate contradictions between active observations. This is a review tool: it does not modify observations automatically.

## How It Works

The `detect_contradictions` MCP tool and the `POST /api/v1/memory_entities/:id/memory_observations/detect_contradictions` REST endpoint scan an entity's active observations plus observations from 1-hop related entities. They look for pairs that are:

1. **Semantically similar** — cosine distance between their vector embeddings is below the `max_distance` threshold (default `0.35`).
2. **Polarity opposites** — one statement contains negative markers such as `not`, `never`, `deprecated`, `unsupported`, or `removed`, while the other does not.
3. **About the same thing** (1.78.0, with `fact_keywords_enabled` on) — since 1.82.0 the **same subject**: both mention entities and one fact's subjects (its own entity and the entities it mentions, `FactKeywords`) contain the other's. Applying a contradiction obsoletes one side, so being related (one shared mention among others) isn't enough any more. Since 1.85.0 two facts that mention no entity at all no longer make a contradiction: such a pair (very close, `ContradictionDetector::STRICT_MAX_DISTANCE`, 0.15) goes to fact supersede instead (below). Pending paths are computed first. Before 1.78.0, two close facts on one entity were paired whatever they were about, as long as one had a negative word ("It belongs to a User." against "It is not linked to a Team.").

4. **Not two events** (1.85.0) — two facts that both start with a date (`[2026-08-26] …`, a release note or work log) are events, and two events don't contradict.
5. **Not about another project** (1.85.0) — a shared mention counts only when it names something in the facts' own projects: two facts of one owner that only share a mention of another Project root (a shared engine, say) aren't a contradiction pair; the judge decides them through the fallback below. Facts held by two different Project roots compare as unrelated.

6. **Sharing a theme** (1.101.1, with `knowledge_consolidation_enabled` on) — two facts that both have themes of their own must share one that counts, unless they are within 0.10 of each other or are the same `Key: value` line with another value. A fact with no theme pairs as before. See [Pairing by a shared theme](#pairing-by-a-shared-theme) below. A pair with a **work log** on either side (an experience fact, or one the labelling pass gave that kind) is never a contradiction: it was true when written.

**The no-mention fallback (1.85.0).** In production most contradiction rows came from the 0.15 fallback, and the real ones among them were all "a newer procedure replaces the older one". The scheduled stale scan sends those pairs through fact supersede's own filters (`FactSupersede::ContradictionFallback`): skipped while either side's LLM words are pending, across projects, or when `LegacyGuard` keeps the older one; then the judge (task `judge`), with the newer observation as the fact, at most 10 calls per scan. Only a `superseded` verdict queues a `fact_supersede` row (payload `origin: "contradiction_fallback"`). Applying it retires or supersedes the older observation and names the newer one in the obsolete reason (it isn't a tagged source fact, so it isn't recorded in `outdated_by`, and the row is never auto-applied). The `detect_contradictions` tool returns real contradiction pairs only.

When a candidate is found, it is returned with a `confidence` score and written as a `contradictions` `MaintenanceReport` for operator review. Review rows show both keyword paths, the shared names in bold, computed when the row is shown (nothing about the paths is stored in the row, which MCP review tools return verbatim).

## Pairing by a shared theme

Since 1.101.1 (Dream State R4-2), while `knowledge_consolidation_enabled` is on, the [topic labels](dream_state.md#knowledge-consolidation) decide which facts may be compared at all. One class holds the rule, `TopicLabels::Pairing`, for the contradiction pass, the "Outdated by a fact" candidates (`FactSupersede::Candidates`), the no-mention fallback, the "fixed by" links and the review policy:

- Two facts that **both have themes** pair only when they share one. Only a fact's own themes count, whoever gave them, each read as its canonical label; an entity's or a project's theme isn't inherited here, an ignored label doesn't count, and aspects don't either (16 of them say too little).
- A fact with **no theme** pairs as before.
- **Within 0.10** two facts pair whatever their themes: they say nearly the same thing.
- **A theme that is too common doesn't count.** `pairing_theme_max_percent` (System › Settings › Review policies, "Common theme limit for pairing (%)", default 35, 10 to 100, 100 turns it off): a theme on more than that share of a project's active labelled facts is left out for pairs whose source fact (for a contradiction, the newer one) is in that project. It stays on its facts, and may count in another project. Under 20 labelled facts there is no limit. A fact whose themes are all too common pairs only within 0.10.
- A `replaces:` term or the operator's search text still reaches a source fact's candidate across themes.

The themes narrow; they never widen: the keyword checks above still apply to what is left (not to the "fixed by" links, where the judge decides). Pending review rows whose facts were labelled after the row was written are dismissed by the no-shared-subject policy ("the facts share no theme", `ReviewPolicies::ThemeCheck`). So are those about a fact that reads as a work log since then ("a work log is never outdated or contradicted", `ReviewPolicies::WorkLogCheck`): the older fact of an "Outdated by a fact" row, either fact of a contradiction.

**What the judge is told.** With labels on, the prompt also carries each fact's kind and the labels a statement shares with the fact (too common ones and aspects included), as data. When the fact is a `fix` and the statement an older `issue`, the judge has a fourth verdict, `resolves`: the fact fixes the problem the statement reports. That isn't outdated: both stay active, no review row is written, and a pending row it hadn't judged is dismissed ("the judge found it a resolution"). The "fixed by" link itself is written by the idle pass ([dream state](dream_state.md#knowledge-consolidation)). For any other pair `resolves` counts as an unknown verdict, so the pair stays unjudged. While the judge's chain names a cloud provider, a label is sent only under the cloud rule for labels.

## Triggering Detection

- **MCP**: `detect_contradictions(entity_id, max_distance: 0.35, max_results: 20)`
- **REST**: `POST /api/v1/memory_entities/:memory_entity_id/memory_observations/detect_contradictions?max_distance=0.35&max_results=20`

The feature requires vector embeddings and the `enable_contradiction_detection` setting (enabled by default). If vectors are unavailable or the flag is disabled, the tool returns an empty candidate list.

## Review

Contradictions are stored as `MaintenanceReport` records with `report_type: "contradictions"`. Use the existing `get_maintenance_reports` tool or `GET /api/v1/maintenance/reports` endpoints to review them and decide which observation to keep, supersede, or obsolete.

## Limitations

- Polarity detection is a keyword heuristic, not natural-language inference.
- Detection is limited to the target entity and its 1-hop neighbors.
- High vector similarity does not guarantee a contradiction; candidates should always be reviewed.
- Keyword paths only know the project's entities: two facts about the same concept that no entity names count as "mention nothing". Since 1.85.0 they never make a contradiction pair; within the strict distance they go to fact supersede's judge (the fallback above).
