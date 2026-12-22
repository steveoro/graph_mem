-- Guards: each one stops the script before anything is written (SIGNAL rolls the transaction back).
-- After the structure, the staged values: this path skips the validations of the models, so a value that
-- MemoryEntity, MemoryObservation, MemoryRelation, TopicLabel, TopicAssignment or FactResolution would
-- refuse is refused here, the message naming the field and the row (blank as Rails reads it: empty or only
-- whitespace, Unicode spaces included), tags or properties that are not JSON at all included (the merge would
-- otherwise fail in JSON_EXTRACT, naming no row). The lifecycle links are mapped by the merge and checked after
-- it (07). Last, a created_at or updated_at more than a day ahead of the clock here is refused.
-- Before them, the staged labels are trimmed and squeezed: the guards measure that form (as TopicLabel.clean
-- does) and the merge writes it.
UPDATE gm_stage_labels SET label = TRIM(REGEXP_REPLACE(label,
  '[[:space:]\\x{85}\\x{A0}\\x{1680}\\x{2000}-\\x{200A}\\x{2028}\\x{2029}\\x{202F}\\x{205F}\\x{3000}]+', ' '));
DELIMITER //
BEGIN NOT ATOMIC
  DECLARE here VARCHAR(255) DEFAULT NULL;
  DECLARE theirs VARCHAR(255) DEFAULT NULL;
  DECLARE msg VARCHAR(512) DEFAULT NULL;
  DECLARE blank VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci
    DEFAULT '^[[:space:]\\x{85}\\x{A0}\\x{1680}\\x{2000}-\\x{200A}\\x{2028}\\x{2029}\\x{202F}\\x{205F}\\x{3000}]*$';
  DECLARE latest DATETIME(6) DEFAULT UTC_TIMESTAMP(6) + INTERVAL 1 DAY;
  SET here = (SELECT MAX(version) FROM schema_migrations);
  SET theirs = (SELECT v FROM gm_stage_meta WHERE k = 'schema');
  IF COALESCE(@gm_lock, 0) <> 1 THEN
    SET msg = 'graph_mem-sql: the membership lock stayed busy for 60 s (an import, backfill, move or merge holds it); try again shortly';
  ELSEIF theirs IS NULL OR here < theirs THEN
    SET msg = CONCAT('graph_mem-sql: this database is at schema ', here, ', older than the schema of the script (', COALESCE(theirs, 'none'), '); upgrade graph_mem here first');
  ELSEIF here > '{{max_schema}}' THEN
    SET msg = CONCAT('graph_mem-sql v{{format}} supports schemas up to {{max_schema}}, this database is at schema ', here, '; upgrade graph_mem on the source machine and export again');
  ELSEIF EXISTS (SELECT 1 FROM gm_stage_entities s LEFT JOIN gm_stage_entities r ON r.sk = s.root_sk
                 WHERE s.root_sk <> 0 AND (r.sk IS NULL OR r.root_sk <> 0 OR r.entity_type <> 'Project' OR s.entity_type = 'Project')) THEN
    SET msg = 'graph_mem-sql: a staged member has no staged Project root, or a Project is staged as a member';
  ELSEIF EXISTS (SELECT 1 FROM gm_stage_refs r JOIN gm_stage_entities s ON s.sk = r.sk) THEN
    SET msg = 'graph_mem-sql: a staging key names both an entity and a reference';
  ELSEIF EXISTS (SELECT 1 FROM gm_stage_observations o LEFT JOIN gm_stage_entities s ON s.sk = o.entity_sk WHERE s.sk IS NULL) THEN
    SET msg = 'graph_mem-sql: a staged observation has no staged entity';
  ELSEIF EXISTS (SELECT 1 FROM gm_stage_relations r
                 LEFT JOIN gm_stage_entities fe ON fe.sk = r.from_sk LEFT JOIN gm_stage_refs fr ON fr.sk = r.from_sk
                 LEFT JOIN gm_stage_entities te ON te.sk = r.to_sk LEFT JOIN gm_stage_refs tr ON tr.sk = r.to_sk
                 WHERE (fe.sk IS NULL AND fr.sk IS NULL) OR (te.sk IS NULL AND tr.sk IS NULL) OR (fe.sk IS NULL AND te.sk IS NULL)) THEN
    SET msg = 'graph_mem-sql: a staged relation has an end that is not staged, or two references as ends';
  END IF;
  -- MemoryEntity: name and entity_type present; a Project as membership reads it (under the collation)
  -- must be exactly Project, the type the project_id of its members must point at.
  IF msg IS NULL THEN
    SET msg = LEFT((SELECT CONCAT('graph_mem-sql: memory_entities.', problem, ' (staged entity ', sk, ')') FROM (
                      SELECT sk, CASE WHEN name REGEXP blank THEN 'name is blank'
                                      WHEN entity_type REGEXP blank THEN CONCAT('entity_type is blank for "', name, '"')
                                      WHEN entity_type = 'Project' AND BINARY entity_type <> 'Project'
                                        THEN CONCAT('entity_type "', entity_type, '" of "', name, '" is not exactly Project')
                                 END AS problem
                      FROM gm_stage_entities) v
                    WHERE problem IS NOT NULL ORDER BY sk LIMIT 1), 512);
  END IF;
  -- MemoryObservation: status one of STATUSES, content present, confidence 0..1 or NULL, perspective one
  -- of PERSPECTIVES or NULL, valid_until not before valid_from, tags an array of strings.
  IF msg IS NULL THEN
    SET msg = LEFT((SELECT CONCAT('graph_mem-sql: memory_observations.', problem, ' (staged observation ', sk, ' on "', name, '")') FROM (
                      SELECT o.sk, e.name,
                             CASE WHEN BINARY o.status NOT IN ('active', 'obsolete', 'superseded')
                                    THEN CONCAT('status "', o.status, '" is not active, obsolete or superseded')
                                  WHEN o.content REGEXP blank THEN 'content is blank'
                                  WHEN o.confidence < 0 OR o.confidence > 1 THEN CONCAT('confidence ', o.confidence, ' is not between 0 and 1')
                                  WHEN BINARY o.perspective NOT IN ('world', 'experience')
                                    THEN CONCAT('perspective "', o.perspective, '" is not world or experience')
                                  WHEN o.valid_until < o.valid_from THEN CONCAT('valid_until ', o.valid_until, ' is before valid_from ', o.valid_from)
                                  WHEN NOT JSON_VALID(o.tags) THEN 'tags is not JSON'
                                  WHEN JSON_VALID(o.tags) AND (JSON_TYPE(o.tags) <> 'ARRAY' OR EXISTS (
                                         SELECT 1 FROM JSON_TABLE(IF(JSON_VALID(o.tags), o.tags, '[]'), '$[*]' COLUMNS (i FOR ORDINALITY)) t
                                         WHERE JSON_TYPE(JSON_EXTRACT(o.tags, CONCAT('$[', t.i - 1, ']'))) <> 'STRING'))
                                    THEN 'tags is not an array of strings'
                             END AS problem
                      FROM gm_stage_observations o JOIN gm_stage_entities e ON e.sk = o.entity_sk) v
                    WHERE problem IS NOT NULL ORDER BY sk LIMIT 1), 512);
  END IF;
  -- MemoryRelation: relation_type present, weight 0 or more or NULL, confidence 0..1 or NULL, properties
  -- a JSON object, status one of STATUSES, ended_at exactly when ended and not more than a day ahead of
  -- the clock here (as the timestamps below), valid_until not before valid_from, and no ended row whose
  -- type reads as part_of (a part_of is never ended).
  IF msg IS NULL THEN
    SET msg = LEFT((SELECT CONCAT('graph_mem-sql: memory_relations.', problem, ' (staged relation ', sk, ' from "', from_name, '" to "', to_name, '")') FROM (
                      SELECT r.sk, COALESCE(fe.name, fr.name) AS from_name, COALESCE(te.name, tr.name) AS to_name,
                             CASE WHEN r.relation_type REGEXP blank THEN 'relation_type is blank'
                                  WHEN r.weight < 0 THEN CONCAT('weight ', r.weight, ' is below 0')
                                  WHEN r.confidence < 0 OR r.confidence > 1 THEN CONCAT('confidence ', r.confidence, ' is not between 0 and 1')
                                  WHEN NOT JSON_VALID(r.properties) THEN 'properties is not JSON'
                                  WHEN JSON_VALID(r.properties) AND JSON_TYPE(r.properties) <> 'OBJECT' THEN 'properties is not a JSON object'
                                  WHEN BINARY r.status NOT IN ('active', 'ended') THEN CONCAT('status "', r.status, '" is not active or ended')
                                  WHEN BINARY r.status = 'ended' AND r.ended_at IS NULL THEN 'ended_at is missing on an ended relation'
                                  WHEN BINARY r.status = 'active' AND r.ended_at IS NOT NULL THEN CONCAT('ended_at ', r.ended_at, ' is set on an active relation')
                                  WHEN r.ended_at > latest
                                    THEN CONCAT('ended_at ', r.ended_at, ' is more than a day ahead of the clock here (UTC ', UTC_TIMESTAMP(), ')')
                                  WHEN r.valid_until < r.valid_from THEN CONCAT('valid_until ', r.valid_until, ' is before valid_from ', r.valid_from)
                                  WHEN BINARY r.status = 'ended' AND r.relation_type = 'part_of' THEN CONCAT('status is ended on a "', r.relation_type, '" relation: a part_of is never ended')
                             END AS problem
                      FROM gm_stage_relations r
                      LEFT JOIN gm_stage_entities fe ON fe.sk = r.from_sk LEFT JOIN gm_stage_refs fr ON fr.sk = r.from_sk
                      LEFT JOIN gm_stage_entities te ON te.sk = r.to_sk LEFT JOIN gm_stage_refs tr ON tr.sk = r.to_sk) v
                    WHERE problem IS NOT NULL ORDER BY sk LIMIT 1), 512);
  END IF;
  -- TopicLabel: label_group one of GROUPS, the form rules (1-40 characters with a letter and no | , or ;), and
  -- a key that is its label's: lowercase with "_" and "-" dropped, as FactKeywords::LlmWords.key makes it. Its
  -- last word isn't compared, since the key has it in the singular, which SQL can't compute.
  IF msg IS NULL THEN
    SET msg = LEFT((SELECT CONCAT('graph_mem-sql: topic_labels.', problem, ' (staged label ', sk, ')') FROM (
                      SELECT sk, CASE WHEN BINARY label_group NOT IN ('aspect', 'theme')
                                        THEN CONCAT('label_group "', label_group, '" of "', label, '" is not aspect or theme')
                                      WHEN CHAR_LENGTH(label) NOT BETWEEN 1 AND 40 OR label NOT REGEXP '\\p{L}' OR label REGEXP '[|,;]'
                                        THEN CONCAT('label "', label, '" is not 1-40 characters with a letter and no | , or ;')
                                      WHEN label_key = '' OR BINARY REGEXP_REPLACE(label_key, '[^ ]*$', '')
                                             <> BINARY REGEXP_REPLACE(REPLACE(REPLACE(LOWER(label), '_', ''), '-', ''), '[^ ]*$', '')
                                        THEN CONCAT('key "', label_key, '" is not the key of "', label, '"')
                                 END AS problem
                      FROM gm_stage_labels) v
                    WHERE problem IS NOT NULL ORDER BY sk LIMIT 1), 512);
  END IF;
  -- TopicAssignment: a staged label, exactly one of a staged entity (not a reference) and a staged
  -- observation, source one of SOURCES. FactResolution: two staged observations, not the same one, and source.
  IF msg IS NULL THEN
    SET msg = LEFT((SELECT CONCAT('graph_mem-sql: topic_assignments.', problem, ' (staged label assignment ', n, IF(label IS NULL, '', CONCAT(' of "', label, '"')), ')') FROM (
                      SELECT a.n, l.label,
                             CASE WHEN l.sk IS NULL THEN CONCAT('topic_label_id names ', a.label_sk, ', which is no staged label')
                                  WHEN a.entity_sk IS NULL AND a.observation_sk IS NULL THEN 'memory_entity_id and memory_observation_id are both missing'
                                  WHEN a.entity_sk IS NOT NULL AND a.observation_sk IS NOT NULL THEN 'memory_entity_id and memory_observation_id are both set'
                                  WHEN a.entity_sk IS NOT NULL AND e.sk IS NULL THEN CONCAT('memory_entity_id names ', a.entity_sk, ', which is no staged entity')
                                  WHEN a.observation_sk IS NOT NULL AND o.sk IS NULL
                                    THEN CONCAT('memory_observation_id names ', a.observation_sk, ', which is no staged observation')
                                  WHEN BINARY a.source NOT IN ('pass', 'operator', 'agent') THEN CONCAT('source "', a.source, '" is not pass, operator or agent')
                             END AS problem
                      FROM gm_stage_label_assignments a LEFT JOIN gm_stage_labels l ON l.sk = a.label_sk
                      LEFT JOIN gm_stage_entities e ON e.sk = a.entity_sk LEFT JOIN gm_stage_observations o ON o.sk = a.observation_sk) v
                    WHERE problem IS NOT NULL ORDER BY n LIMIT 1), 512);
  END IF;
  IF msg IS NULL THEN
    SET msg = LEFT((SELECT CONCAT('graph_mem-sql: fact_resolutions.', problem, ' (staged fact resolution ', n, ')') FROM (
                      SELECT r.n, CASE WHEN r.issue_observation_sk IS NULL THEN 'issue_observation_id is missing'
                                       WHEN r.fix_observation_sk IS NULL THEN 'fix_observation_id is missing'
                                       WHEN i.sk IS NULL THEN CONCAT('issue_observation_id names ', r.issue_observation_sk, ', which is no staged observation')
                                       WHEN f.sk IS NULL THEN CONCAT('fix_observation_id names ', r.fix_observation_sk, ', which is no staged observation')
                                       WHEN i.sk = f.sk THEN CONCAT('fix_observation_id names ', f.sk, ', the issue itself')
                                       WHEN BINARY r.source NOT IN ('pass', 'operator', 'agent') THEN CONCAT('source "', r.source, '" is not pass, operator or agent')
                                  END AS problem
                      FROM gm_stage_fact_resolutions r LEFT JOIN gm_stage_observations i ON i.sk = r.issue_observation_sk
                      LEFT JOIN gm_stage_observations f ON f.sk = r.fix_observation_sk) v
                    WHERE problem IS NOT NULL ORDER BY n LIMIT 1), 512);
  END IF;
  -- Timestamps are UTC (as Rails stores them and the writer exports them). One more than a day ahead of
  -- the UTC clock here (the allowance is for clock skew) would win every newer-wins compare until then.
  IF msg IS NULL THEN
    SET msg = LEFT((SELECT CONCAT('graph_mem-sql: ', tbl, IF(created_at > latest, '.created_at ', '.updated_at '),
                                  IF(created_at > latest, created_at, updated_at), ' is more than a day ahead of the clock here (UTC ',
                                  UTC_TIMESTAMP(), '): ', who)
                    FROM (SELECT 1 AS pos, sk, 'memory_entities' AS tbl, created_at, updated_at, CONCAT('staged entity ', sk, ' "', name, '"') AS who
                            FROM gm_stage_entities
                          UNION ALL
                          SELECT 2, o.sk, 'memory_observations', o.created_at, o.updated_at, CONCAT('staged observation ', o.sk, ' on "', e.name, '"')
                            FROM gm_stage_observations o JOIN gm_stage_entities e ON e.sk = o.entity_sk
                          UNION ALL
                          SELECT 3, r.sk, 'memory_relations', r.created_at, r.updated_at,
                                 CONCAT('staged relation ', r.sk, ' from "', COALESCE(fe.name, fr.name), '" to "', COALESCE(te.name, tr.name), '"')
                            FROM gm_stage_relations r
                            LEFT JOIN gm_stage_entities fe ON fe.sk = r.from_sk LEFT JOIN gm_stage_refs fr ON fr.sk = r.from_sk
                            LEFT JOIN gm_stage_entities te ON te.sk = r.to_sk LEFT JOIN gm_stage_refs tr ON tr.sk = r.to_sk
                          UNION ALL
                          SELECT 4, a.n, 'topic_assignments', a.created_at, NULL, CONCAT('staged label assignment ', a.n, ' of "', l.label, '"')
                            FROM gm_stage_label_assignments a JOIN gm_stage_labels l ON l.sk = a.label_sk
                          UNION ALL
                          SELECT 5, r.n, 'fact_resolutions', r.created_at, NULL, CONCAT('staged fact resolution ', r.n) FROM gm_stage_fact_resolutions r) t
                    WHERE created_at > latest OR updated_at > latest ORDER BY pos, sk LIMIT 1), 512);
  END IF;
  IF msg IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = msg;
  END IF;
END//
DELIMITER ;
