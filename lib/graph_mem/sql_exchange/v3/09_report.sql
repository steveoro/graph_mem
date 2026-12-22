-- The report: the counts per table and action, then every affected row (unchanged rows, and new or skipped label
-- assignments and links, are only counted).
SELECT tbl AS `table`, action, n AS `rows` FROM gm_report
  ORDER BY FIELD(tbl, 'memory_entities', 'memory_observations', 'memory_relations', 'topic_labels', 'topic_assignments', 'fact_resolutions'),
           FIELD(action, 'new', 'claimed', 'updated', 'replaced', 'unchanged', 'kept_local', 'skipped_link',
                 'skipped_ignored', 'skipped_unknown', 'skipped_pass', 'skipped_self');
SELECT tbl AS `table`, action, target_id AS id, project, entity, detail, changed FROM gm_touched
  ORDER BY FIELD(tbl, 'memory_entities', 'memory_observations', 'memory_relations', 'topic_labels', 'topic_assignments', 'fact_resolutions'),
           FIELD(action, 'new', 'claimed', 'updated', 'replaced', 'unchanged', 'kept_local', 'skipped_link', 'dropped_link'), target_id;
COMMIT;
