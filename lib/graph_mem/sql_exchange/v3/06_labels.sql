-- Topic labels, on the facts and entities mapped above. gm_local_labels: each label here with the label it reads as, the
-- end of its variant chain (each label visited once). A staged label maps onto the label here with its key, in its group,
-- as read. One that reads as an ignored label here skips its assignments (skipped_ignored: the operator here hid it). A
-- theme with no such key here is added below; an aspect with none is skipped (skipped_unknown: the aspects are a closed
-- list), and so is a label whose key the other group has here (a key is unique across both). keep_sk: one staged label
-- stands for those that share a key.
INSERT INTO gm_local_labels (id, reads_as_id)
  WITH RECURSIVE chain (start_id, id, depth) AS (
    SELECT id, id, 0 FROM topic_labels
    UNION ALL
    SELECT c.start_id, t.variant_of_id, c.depth + 1 FROM chain c JOIN topic_labels t ON t.id = c.id
    WHERE t.status = 'variant' AND t.variant_of_id IS NOT NULL
  ) CYCLE start_id, id RESTRICT
  SELECT start_id, id FROM (SELECT start_id, id, ROW_NUMBER() OVER (PARTITION BY start_id ORDER BY depth DESC) AS place FROM chain) v WHERE place = 1;
INSERT INTO gm_map_labels (sk, keep_sk, target_id, action)
  SELECT s.sk, MIN(s.sk) OVER (PARTITION BY s.label_group, s.label_key), t.id,
         CASE WHEN t.status = 'ignored' THEN 'skipped_ignored'
              WHEN k.id IS NOT NULL AND k.label_group <> s.label_group THEN 'skipped_unknown'
              WHEN k.id IS NULL AND s.label_group = 'aspect' THEN 'skipped_unknown' END
  FROM gm_stage_labels s LEFT JOIN topic_labels k ON k.`key` = s.label_key
  LEFT JOIN gm_local_labels c ON c.id = k.id AND k.label_group = s.label_group LEFT JOIN topic_labels t ON t.id = c.reads_as_id;
-- One assignment per label and fact, or label and entity, here: of several staged ones that map onto it, the strongest
-- origin's (operator, then agent, then pass: TopicAssignment::RANK), then the earliest.
INSERT INTO gm_map_assignments (n, label_sk, entity_id, observation_id, source, created_at, action)
  SELECT v.n, v.keep_sk, v.entity_id, v.observation_id, v.source, v.created_at, v.action
  FROM (SELECT a.n, l.keep_sk, e.target_id AS entity_id, o.target_id AS observation_id, a.source, a.created_at, l.action,
               ROW_NUMBER() OVER (PARTITION BY COALESCE(l.target_id, -l.keep_sk), e.target_id, o.target_id
                                  ORDER BY FIELD(a.source, 'operator', 'agent', 'pass'), a.created_at, a.n) AS place
        FROM gm_stage_label_assignments a JOIN gm_map_labels l ON l.sk = a.label_sk
        LEFT JOIN gm_map_entities e ON e.sk = a.entity_sk LEFT JOIN gm_map_observations o ON o.sk = a.observation_sk) v
  WHERE v.place = 1;
-- Where the fact or the entity carries the label here already (its own row, or a variant's), only a stronger origin
-- replaces what it carries.
INSERT INTO gm_held_assignments (n, id, source)
  SELECT g.n, t.id, t.source FROM gm_map_assignments g JOIN gm_map_labels l ON l.sk = g.label_sk
  JOIN topic_assignments t ON t.memory_entity_id = g.entity_id JOIN gm_local_labels c ON c.id = t.topic_label_id AND c.reads_as_id = l.target_id
  WHERE g.action IS NULL
  UNION ALL
  SELECT g.n, t.id, t.source FROM gm_map_assignments g JOIN gm_map_labels l ON l.sk = g.label_sk
  JOIN topic_assignments t ON t.memory_observation_id = g.observation_id JOIN gm_local_labels c ON c.id = t.topic_label_id AND c.reads_as_id = l.target_id
  WHERE g.action IS NULL;
UPDATE gm_map_assignments g JOIN (SELECT n, MAX(FIELD(source, 'pass', 'agent', 'operator')) AS held FROM gm_held_assignments GROUP BY n) h ON h.n = g.n
  SET g.local_source = ELT(h.held, 'pass', 'agent', 'operator'),
      g.action = IF(FIELD(g.source, 'pass', 'agent', 'operator') > h.held, 'replaced', 'unchanged');
-- A label of the source's pass is skipped on a fact or an entity the pass here has answered (a state row with
-- classified_at; one with failed attempts only is no answer). The operator's and the agents' always come in.
UPDATE gm_map_assignments g SET g.action = 'skipped_pass'
  WHERE g.action IS NULL AND g.source = 'pass'
    AND (EXISTS (SELECT 1 FROM consolidation_entities c WHERE c.memory_entity_id = g.entity_id AND c.classified_at IS NOT NULL)
         OR EXISTS (SELECT 1 FROM consolidation_facts c WHERE c.memory_observation_id = g.observation_id AND c.classified_at IS NOT NULL));
UPDATE gm_map_assignments SET action = 'new' WHERE action IS NULL;
-- The new themes, one row per key, for those with an assignment to write: counting and learned, as the pass adds one.
-- Its next count sets their uses and their projects.
INSERT INTO topic_labels (`key`, label, label_group, status, source, uses, holders, projects, own_project_ids, created_at, updated_at)
  SELECT s.label_key, s.label, s.label_group, 'counting', 'learned', 0, 0, 0, '[]', UTC_TIMESTAMP(6), UTC_TIMESTAMP(6)
  FROM gm_map_labels l JOIN gm_stage_labels s ON s.sk = l.sk
  WHERE l.sk = l.keep_sk AND l.target_id IS NULL AND l.action IS NULL
    AND EXISTS (SELECT 1 FROM gm_map_assignments g WHERE g.label_sk = l.sk AND g.action = 'new')
  ORDER BY s.sk;
UPDATE gm_map_labels l JOIN gm_stage_labels s ON s.sk = l.sk JOIN topic_labels t ON t.`key` = s.label_key
  SET l.target_id = t.id, l.action = 'new' WHERE l.sk = l.keep_sk AND l.target_id IS NULL AND l.action IS NULL;
-- The replaced rows are kept as the audit rows need them (the snapshot Auditable writes), then deleted.
INSERT INTO gm_removed (auditable_type, auditable_id, snapshot)
  SELECT 'TopicAssignment', t.id,
         JSON_OBJECT('id', t.id, 'topic_label_id', t.topic_label_id, 'memory_observation_id', t.memory_observation_id,
                     'memory_entity_id', t.memory_entity_id, 'source', t.source, 'created_at', t.created_at)
  FROM gm_map_assignments g JOIN gm_held_assignments h ON h.n = g.n JOIN topic_assignments t ON t.id = h.id WHERE g.action = 'replaced';
DELETE t FROM topic_assignments t JOIN gm_removed r ON r.auditable_id = t.id WHERE r.auditable_type = 'TopicAssignment';
INSERT INTO topic_assignments (topic_label_id, memory_observation_id, memory_entity_id, source, created_at)
  SELECT l.target_id, g.observation_id, g.entity_id, g.source, g.created_at
  FROM gm_map_assignments g JOIN gm_map_labels l ON l.sk = g.label_sk WHERE g.action IN ('new', 'replaced') ORDER BY g.n;
UPDATE gm_map_assignments g JOIN gm_map_labels l ON l.sk = g.label_sk
  JOIN topic_assignments t ON t.topic_label_id = l.target_id AND t.memory_entity_id = g.entity_id
  SET g.target_id = t.id WHERE g.action IN ('new', 'replaced');
UPDATE gm_map_assignments g JOIN gm_map_labels l ON l.sk = g.label_sk
  JOIN topic_assignments t ON t.topic_label_id = l.target_id AND t.memory_observation_id = g.observation_id
  SET g.target_id = t.id WHERE g.action IN ('new', 'replaced');
-- The "fixed by" links, by the same rules on their two facts: one per pair, the strongest origin's; a pair here already
-- is replaced only by a stronger one. Two staged facts that are one fact here make no link (skipped_self).
INSERT INTO gm_map_resolutions (n, issue_id, fix_id, source, created_at, action)
  SELECT v.n, v.issue_id, v.fix_id, v.source, v.created_at, IF(v.issue_id = v.fix_id, 'skipped_self', NULL)
  FROM (SELECT r.n, i.target_id AS issue_id, f.target_id AS fix_id, r.source, r.created_at,
               ROW_NUMBER() OVER (PARTITION BY i.target_id, f.target_id
                                  ORDER BY FIELD(r.source, 'operator', 'agent', 'pass'), r.created_at, r.n) AS place
        FROM gm_stage_fact_resolutions r JOIN gm_map_observations i ON i.sk = r.issue_observation_sk
        JOIN gm_map_observations f ON f.sk = r.fix_observation_sk) v
  WHERE v.place = 1;
UPDATE gm_map_resolutions g JOIN fact_resolutions t ON t.issue_observation_id = g.issue_id AND t.fix_observation_id = g.fix_id
  SET g.local_id = t.id, g.local_source = t.source,
      g.action = IF(FIELD(g.source, 'pass', 'agent', 'operator') > FIELD(t.source, 'pass', 'agent', 'operator'), 'replaced', 'unchanged')
  WHERE g.action IS NULL;
UPDATE gm_map_resolutions SET action = 'new' WHERE action IS NULL;
INSERT INTO gm_removed (auditable_type, auditable_id, snapshot)
  SELECT 'FactResolution', t.id,
         JSON_OBJECT('id', t.id, 'issue_observation_id', t.issue_observation_id, 'fix_observation_id', t.fix_observation_id,
                     'source', t.source, 'created_at', t.created_at)
  FROM gm_map_resolutions g JOIN fact_resolutions t ON t.id = g.local_id WHERE g.action = 'replaced';
DELETE t FROM fact_resolutions t JOIN gm_removed r ON r.auditable_id = t.id WHERE r.auditable_type = 'FactResolution';
INSERT INTO fact_resolutions (issue_observation_id, fix_observation_id, source, created_at)
  SELECT g.issue_id, g.fix_id, g.source, g.created_at FROM gm_map_resolutions g WHERE g.action IN ('new', 'replaced') ORDER BY g.n;
UPDATE gm_map_resolutions g JOIN fact_resolutions t ON t.issue_observation_id = g.issue_id AND t.fix_observation_id = g.fix_id
  SET g.target_id = t.id WHERE g.action IN ('new', 'replaced');
