-- Everything in this file but the staging INSERTs is graph_mem's fixed merge template (format v{{format}}).
-- Recommended: bin/rails graph_mem:import_sql FILE=<this file> [DRY_RUN=1] on the target machine. It
-- validates the file first, runs it in one transaction under the membership lock, canonicalizes the
-- staged relation types with this machine's mappings, recomputes the staged label keys, writes the topic
-- vocabulary's seed where it is missing, and prints the two result tables.
-- By hand, only on a file you exported yourself (a hand run skips the validator):
--   mariadb --table <database> < <this file> > import.log
-- Never with --force: it would keep going past a failed statement and commit a partial merge.
-- A hand run skips the relation-type canonicalization (the next relation-type sweep normalizes those
-- types) and the two label steps: it takes the file's label keys as they are, and on a target whose topic
-- vocabulary was never seeded it knows no aspect, so it skips the aspects' assignments and counts them as
-- skipped_unknown. Either way the script stamps project membership and checks it before COMMIT; embeddings,
-- keywords and trust scores are filled later by the background jobs. Before writing anything it refuses
-- a staged value the models would refuse (a blank name or content, a confidence outside 0..1, tags that
-- are not an array of strings, ...) and a created_at or updated_at more than a day ahead of the clock
-- here, naming the field and the row. An observation's outdated_by link or a relation's superseded_by
-- link the model would refuse is dropped instead (the row keeps its status and reason) and listed in
-- the report as a dropped_link. Relations carry their lifecycle (status, end, validity) under the
-- same newer-wins rule as their other fields; a part_of is never ended.
-- Topic labels and "fixed by" links travel with their origin: a label maps onto the one with its key here
-- (a variant reads as its canonical label), an unknown theme is added, and what is here already is only
-- replaced by a stronger origin (operator, then agent, then pass).
-- A project member with no match in its project claims a global namesake of the same type that has
-- no owned part_of parent (a reference stub's park edge doesn't own), with its part_of subtree,
-- unless a name of that subtree is taken in the project; otherwise it is inserted as a copy and the
-- report says why the namesake was not claimed.
SET NAMES utf8mb4;
SET time_zone = '+00:00';
SET SESSION sql_mode = '{{sql_mode}}';
SET @gm_lock = GET_LOCK(CONCAT('{{lock_prefix}}', ':', DATABASE()), 60);
START TRANSACTION;
DROP TEMPORARY TABLE IF EXISTS gm_stage_meta, gm_stage_entities, gm_stage_aliases, gm_stage_refs, gm_stage_observations,
  gm_stage_relations, gm_stage_labels, gm_stage_label_assignments, gm_stage_fact_resolutions, gm_map_entities, gm_alias_candidates,
  gm_local_observations, gm_map_observations, gm_map_relations, gm_local_labels, gm_map_labels, gm_map_assignments,
  gm_held_assignments, gm_map_resolutions, gm_removed, gm_claim_candidates, gm_claim_subtree, gm_check_ids, gm_touched, gm_report;
CREATE TEMPORARY TABLE gm_stage_meta (k VARCHAR(32) NOT NULL PRIMARY KEY, v TEXT NOT NULL)
  DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_stage_entities (
  sk INT NOT NULL PRIMARY KEY, root_sk INT NOT NULL, name VARCHAR(255) NOT NULL, entity_type VARCHAR(255) NOT NULL,
  aliases TEXT NULL, description TEXT NULL, created_at DATETIME(6) NOT NULL, updated_at DATETIME(6) NOT NULL,
  UNIQUE KEY gm_scope_name (root_sk, name)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_stage_aliases (sk INT NOT NULL, pos INT NOT NULL, alias VARCHAR(255) NOT NULL, PRIMARY KEY (sk, pos))
  DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_stage_refs (
  sk INT NOT NULL PRIMARY KEY, project_name VARCHAR(255) NULL, name VARCHAR(255) NOT NULL, entity_type VARCHAR(255) NOT NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_stage_observations (
  sk INT NOT NULL PRIMARY KEY, entity_sk INT NOT NULL, content TEXT NOT NULL, confidence FLOAT NULL, source VARCHAR(255) NULL,
  valid_from DATETIME(6) NULL, valid_until DATETIME(6) NULL, tags LONGTEXT COLLATE utf8mb4_bin NOT NULL,
  status VARCHAR(255) NOT NULL, obsoleted_at DATETIME(6) NULL, obsolescence_reason VARCHAR(255) NULL,
  perspective VARCHAR(16) NULL, superseded_by_sk INT NULL, outdated_by_sk INT NULL,
  created_at DATETIME(6) NOT NULL, updated_at DATETIME(6) NOT NULL,
  content_sha CHAR(64) AS (SHA2(content, 256)) STORED, UNIQUE KEY gm_entity_content (entity_sk, content_sha)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_stage_relations (
  sk INT NOT NULL PRIMARY KEY, from_sk INT NOT NULL, to_sk INT NOT NULL, relation_type VARCHAR(255) NOT NULL,
  weight FLOAT NULL, confidence FLOAT NULL, properties LONGTEXT COLLATE utf8mb4_bin NOT NULL,
  status VARCHAR(255) NOT NULL, ended_at DATETIME(6) NULL, ended_reason VARCHAR(255) NULL,
  valid_from DATETIME(6) NULL, valid_until DATETIME(6) NULL, superseded_by_sk INT NULL,
  created_at DATETIME(6) NOT NULL, updated_at DATETIME(6) NOT NULL, UNIQUE KEY gm_edge (from_sk, to_sk, relation_type)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_stage_labels (
  sk INT NOT NULL PRIMARY KEY, label_key VARCHAR(64) NOT NULL, label VARCHAR(255) NOT NULL, label_group VARCHAR(255) NOT NULL,
  KEY gm_label_key (label_key)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_stage_label_assignments (
  n INT NOT NULL AUTO_INCREMENT PRIMARY KEY, label_sk INT NOT NULL, entity_sk INT NULL, observation_sk INT NULL,
  source VARCHAR(255) NOT NULL, created_at DATETIME(6) NOT NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_stage_fact_resolutions (
  n INT NOT NULL AUTO_INCREMENT PRIMARY KEY, issue_observation_sk INT NULL, fix_observation_sk INT NULL,
  source VARCHAR(255) NOT NULL, created_at DATETIME(6) NOT NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_map_entities (
  sk INT NOT NULL PRIMARY KEY, is_ref TINYINT NOT NULL, scope_id BIGINT NULL, target_id BIGINT NULL,
  matched_by VARCHAR(16) NULL, alias_tried TINYINT NOT NULL DEFAULT 0, action VARCHAR(16) NULL,
  newer_differs TINYINT NOT NULL DEFAULT 0, alias_suffix TEXT NULL, claim_note VARCHAR(255) NULL, changed LONGTEXT NULL,
  KEY gm_target (target_id)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_alias_candidates (sk INT NOT NULL, target_id BIGINT NOT NULL, PRIMARY KEY (sk, target_id));
CREATE TEMPORARY TABLE gm_claim_candidates (
  sk INT NOT NULL PRIMARY KEY, target_id BIGINT NOT NULL, scope_id BIGINT NOT NULL, note VARCHAR(255) NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_claim_subtree (
  entity_id BIGINT NOT NULL PRIMARY KEY, sk INT NOT NULL, scope_id BIGINT NOT NULL, name VARCHAR(255) NOT NULL, KEY gm_scope_name (scope_id, name)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_local_observations (
  id BIGINT NOT NULL PRIMARY KEY, entity_id BIGINT NOT NULL, content_sha CHAR(64) NOT NULL, active TINYINT NOT NULL,
  KEY gm_entity_content (entity_id, content_sha)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_map_observations (
  sk INT NOT NULL PRIMARY KEY, entity_id BIGINT NOT NULL, target_id BIGINT NULL, action VARCHAR(16) NULL,
  status VARCHAR(255) NULL, obsoleted_at DATETIME(6) NULL, superseded_by_id BIGINT NULL, outdated_by_id BIGINT NULL,
  link_note VARCHAR(255) NULL, changed LONGTEXT NULL, KEY gm_target (target_id)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_map_relations (
  sk INT NOT NULL PRIMARY KEY, from_id BIGINT NULL, to_id BIGINT NULL, crossing TINYINT NOT NULL, part_of TINYINT NOT NULL,
  target_id BIGINT NULL, action VARCHAR(16) NULL, detail VARCHAR(255) NULL, changed LONGTEXT NULL,
  superseded_by_id BIGINT NULL, link_note VARCHAR(255) NULL, KEY gm_target (target_id), KEY gm_from (from_id)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_local_labels (id BIGINT NOT NULL PRIMARY KEY, reads_as_id BIGINT NOT NULL);
CREATE TEMPORARY TABLE gm_map_labels (
  sk INT NOT NULL PRIMARY KEY, keep_sk INT NOT NULL, target_id BIGINT NULL, action VARCHAR(16) NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_map_assignments (
  n INT NOT NULL PRIMARY KEY, label_sk INT NOT NULL, entity_id BIGINT NULL, observation_id BIGINT NULL, source VARCHAR(16) NOT NULL,
  created_at DATETIME(6) NOT NULL, local_source VARCHAR(16) NULL, target_id BIGINT NULL, action VARCHAR(16) NULL,
  KEY gm_label (label_sk)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_held_assignments (n INT NOT NULL, id BIGINT NOT NULL, source VARCHAR(16) NOT NULL, PRIMARY KEY (n, id))
  DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_map_resolutions (
  n INT NOT NULL PRIMARY KEY, issue_id BIGINT NOT NULL, fix_id BIGINT NOT NULL, source VARCHAR(16) NOT NULL,
  created_at DATETIME(6) NOT NULL, local_id BIGINT NULL, local_source VARCHAR(16) NULL, target_id BIGINT NULL, action VARCHAR(16) NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_removed (
  auditable_type VARCHAR(32) NOT NULL, auditable_id BIGINT NOT NULL, snapshot LONGTEXT NOT NULL, PRIMARY KEY (auditable_type, auditable_id)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TEMPORARY TABLE gm_check_ids (id BIGINT NOT NULL PRIMARY KEY);
CREATE TEMPORARY TABLE gm_touched (
  tbl VARCHAR(32) NOT NULL, action VARCHAR(16) NOT NULL, target_id BIGINT NULL, project VARCHAR(255) NULL,
  entity VARCHAR(255) NULL, detail VARCHAR(600) NULL, changed LONGTEXT NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TEMPORARY TABLE gm_report (tbl VARCHAR(32) NOT NULL, action VARCHAR(16) NOT NULL, n INT NOT NULL, PRIMARY KEY (tbl, action))
  DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
