/*M!999999\- enable the sandbox mode */ 

/*!40101 SET @OLD_CHARACTER_SET_CLIENT=@@CHARACTER_SET_CLIENT */;
/*!40101 SET @OLD_CHARACTER_SET_RESULTS=@@CHARACTER_SET_RESULTS */;
/*!40101 SET @OLD_COLLATION_CONNECTION=@@COLLATION_CONNECTION */;
/*!40101 SET NAMES utf8mb4 */;
/*!40103 SET @OLD_TIME_ZONE=@@TIME_ZONE */;
/*!40103 SET TIME_ZONE='+00:00' */;
/*!40014 SET @OLD_UNIQUE_CHECKS=@@UNIQUE_CHECKS, UNIQUE_CHECKS=0 */;
/*!40014 SET @OLD_FOREIGN_KEY_CHECKS=@@FOREIGN_KEY_CHECKS, FOREIGN_KEY_CHECKS=0 */;
/*!40101 SET @OLD_SQL_MODE=@@SQL_MODE, SQL_MODE='NO_AUTO_VALUE_ON_ZERO' */;
/*M!100616 SET @OLD_NOTE_VERBOSITY=@@NOTE_VERBOSITY, NOTE_VERBOSITY=0 */;
DROP TABLE IF EXISTS `activity_marks`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `activity_marks` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `source` varchar(16) NOT NULL,
  `active_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_activity_marks_on_source` (`source`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `agent_contexts`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `agent_contexts` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `client_id` varchar(255) NOT NULL,
  `current_project_id` bigint(20) DEFAULT NULL,
  `last_seen_at` datetime(6) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `last_tool_name` varchar(255) DEFAULT NULL,
  `context_set_at` datetime(6) DEFAULT NULL,
  `last_session_id` varchar(255) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_agent_contexts_on_client_id` (`client_id`),
  KEY `index_agent_contexts_on_current_project_id` (`current_project_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `ar_internal_metadata`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `ar_internal_metadata` (
  `key` varchar(255) NOT NULL,
  `value` varchar(255) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`key`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `audit_logs`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `audit_logs` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `auditable_type` varchar(255) NOT NULL,
  `auditable_id` bigint(20) NOT NULL,
  `action` varchar(255) NOT NULL,
  `actor` varchar(255) DEFAULT NULL,
  `changed_fields` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`changed_fields`)),
  `created_at` datetime(6) NOT NULL,
  `reason` varchar(255) DEFAULT NULL,
  `change_set_id` bigint(20) DEFAULT NULL,
  `actor_claim` varchar(255) DEFAULT NULL,
  `tool_name` varchar(64) DEFAULT NULL,
  `request_id` varchar(255) DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `index_audit_logs_on_auditable_type_and_auditable_id` (`auditable_type`,`auditable_id`),
  KEY `index_audit_logs_on_created_at` (`created_at`),
  KEY `index_audit_logs_on_change_set_id` (`change_set_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `change_sets`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `change_sets` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `uuid` varchar(36) NOT NULL,
  `kind` varchar(64) NOT NULL,
  `actor` varchar(255) DEFAULT NULL,
  `summary` varchar(255) DEFAULT NULL,
  `subject_type` varchar(32) DEFAULT NULL,
  `subject_id` bigint(20) DEFAULT NULL,
  `undo_strategy` varchar(16) NOT NULL DEFAULT 'audit',
  `not_undoable_reason` varchar(64) DEFAULT NULL,
  `snapshot` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`snapshot`)),
  `snapshot_bytes` int(11) DEFAULT NULL,
  `undoable_until` datetime(6) DEFAULT NULL,
  `undone_at` datetime(6) DEFAULT NULL,
  `undone_by` varchar(255) DEFAULT NULL,
  `undo_of_id` bigint(20) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `actor_claim` varchar(255) DEFAULT NULL,
  `tool_name` varchar(64) DEFAULT NULL,
  `request_id` varchar(255) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_change_sets_on_uuid` (`uuid`),
  KEY `index_change_sets_on_undo_of_id` (`undo_of_id`),
  KEY `index_change_sets_on_created_at` (`created_at`),
  KEY `index_change_sets_on_subject_type_and_subject_id` (`subject_type`,`subject_id`),
  KEY `index_change_sets_on_actor_and_created_at` (`actor`,`created_at`),
  KEY `index_change_sets_on_kind_and_created_at` (`kind`,`created_at`),
  CONSTRAINT `fk_rails_c11ef78ab6` FOREIGN KEY (`undo_of_id`) REFERENCES `change_sets` (`id`) ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `compaction_runs`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `compaction_runs` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `status` varchar(255) NOT NULL DEFAULT 'idle',
  `cursor_entity_id` bigint(20) DEFAULT NULL,
  `phase` varchar(255) DEFAULT NULL,
  `stats` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`stats`)),
  `pause_requested` tinyint(1) NOT NULL DEFAULT 0,
  `started_at` datetime(6) DEFAULT NULL,
  `finished_at` datetime(6) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `operation_progress_id` bigint(20) DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `index_compaction_runs_on_status` (`status`),
  KEY `index_compaction_runs_on_created_at` (`created_at`),
  KEY `index_compaction_runs_on_operation_progress_id` (`operation_progress_id`),
  CONSTRAINT `fk_rails_3c6a427e3c` FOREIGN KEY (`operation_progress_id`) REFERENCES `operation_progresses` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `consolidation_entities`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `consolidation_entities` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `memory_entity_id` bigint(20) NOT NULL,
  `content_sha` varchar(64) NOT NULL,
  `attempts` int(11) NOT NULL DEFAULT 0,
  `classified_at` datetime(6) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_consolidation_entities_on_memory_entity_id` (`memory_entity_id`),
  CONSTRAINT `fk_rails_f446fbeea3` FOREIGN KEY (`memory_entity_id`) REFERENCES `memory_entities` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `consolidation_facts`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `consolidation_facts` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `memory_observation_id` bigint(20) NOT NULL,
  `kind` varchar(16) DEFAULT NULL,
  `content_sha` varchar(64) NOT NULL,
  `attempts` int(11) NOT NULL DEFAULT 0,
  `classified_at` datetime(6) DEFAULT NULL,
  `resolutions_checked_at` datetime(6) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_consolidation_facts_on_memory_observation_id` (`memory_observation_id`),
  CONSTRAINT `fk_rails_ebbcfd83b6` FOREIGN KEY (`memory_observation_id`) REFERENCES `memory_observations` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `entity_reads`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `entity_reads` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `memory_entity_id` bigint(20) NOT NULL,
  `read_on` date NOT NULL,
  `returned` int(11) NOT NULL DEFAULT 0,
  `opened` int(11) NOT NULL DEFAULT 0,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_entity_reads_on_memory_entity_id_and_read_on` (`memory_entity_id`,`read_on`),
  CONSTRAINT `fk_rails_6586dfff1b` FOREIGN KEY (`memory_entity_id`) REFERENCES `memory_entities` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_uca1400_ai_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `entity_type_mappings`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `entity_type_mappings` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `canonical_type` varchar(255) NOT NULL,
  `variant` varchar(255) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_entity_type_mappings_on_variant` (`variant`),
  KEY `index_entity_type_mappings_on_canonical_type` (`canonical_type`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `fact_resolutions`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `fact_resolutions` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `issue_observation_id` bigint(20) NOT NULL,
  `fix_observation_id` bigint(20) NOT NULL,
  `source` varchar(16) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_fact_resolutions_on_pair` (`issue_observation_id`,`fix_observation_id`),
  KEY `index_fact_resolutions_on_fix_observation_id` (`fix_observation_id`),
  CONSTRAINT `fk_rails_0acb6db901` FOREIGN KEY (`fix_observation_id`) REFERENCES `memory_observations` (`id`) ON DELETE CASCADE,
  CONSTRAINT `fk_rails_2ba3b1ee05` FOREIGN KEY (`issue_observation_id`) REFERENCES `memory_observations` (`id`) ON DELETE CASCADE,
  CONSTRAINT `fact_resolutions_not_self` CHECK (`issue_observation_id` <> `fix_observation_id`),
  CONSTRAINT `fact_resolutions_source` CHECK (`source` in ('pass','operator','agent'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `maintenance_report_rows`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `maintenance_report_rows` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `maintenance_report_id` bigint(20) DEFAULT NULL,
  `report_type` varchar(255) NOT NULL,
  `row_uuid` varchar(255) NOT NULL,
  `kind` varchar(255) NOT NULL,
  `status` varchar(255) NOT NULL DEFAULT 'active',
  `signature` varchar(255) NOT NULL,
  `payload` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`payload`)),
  `edited_payload` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`edited_payload`)),
  `resolution_reason` text DEFAULT NULL,
  `applied_at` datetime(6) DEFAULT NULL,
  `dismissed_at` datetime(6) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `stale_entity_id` bigint(20) GENERATED ALWAYS AS (case when `kind` = 'stale_memory' and coalesce(json_value(`edited_payload`,'$.entity_id'),json_value(`payload`,'$.entity_id')) regexp '^[0-9]{1,18}([.][0-9]+)?$' then floor(cast(coalesce(json_value(`edited_payload`,'$.entity_id'),json_value(`payload`,'$.entity_id')) as decimal(30,6))) else NULL end) VIRTUAL,
  `group_key` varchar(191) DEFAULT NULL,
  `anchor_entity_id` bigint(20) DEFAULT NULL,
  `project_id` bigint(20) DEFAULT NULL,
  `priority` int(11) NOT NULL DEFAULT 0,
  `confidence` decimal(4,3) DEFAULT NULL,
  `expires_at` datetime(6) DEFAULT NULL,
  `resolved_by` varchar(64) DEFAULT NULL,
  `change_set_id` bigint(20) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_maintenance_report_rows_on_report_and_uuid` (`maintenance_report_id`,`row_uuid`),
  KEY `index_maintenance_report_rows_on_report_type_and_signature` (`report_type`,`signature`),
  KEY `index_maintenance_report_rows_on_status` (`status`),
  KEY `index_maintenance_report_rows_on_kind` (`kind`),
  KEY `index_maintenance_report_rows_on_dismissed_at` (`dismissed_at`),
  KEY `index_maintenance_report_rows_on_applied_at` (`applied_at`),
  KEY `index_mrr_stale_candidates` (`stale_entity_id`,`report_type`),
  KEY `index_mrr_on_type_status_priority` (`report_type`,`status`,`priority`),
  KEY `index_mrr_on_type_status_group` (`report_type`,`status`,`group_key`),
  KEY `index_mrr_on_project_status` (`project_id`,`status`),
  KEY `index_maintenance_report_rows_on_expires_at` (`expires_at`),
  KEY `index_maintenance_report_rows_on_change_set_id` (`change_set_id`),
  CONSTRAINT `fk_rails_3c6f7987ba` FOREIGN KEY (`maintenance_report_id`) REFERENCES `maintenance_reports` (`id`) ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `maintenance_report_suppressions`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `maintenance_report_suppressions` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `report_type` varchar(255) NOT NULL,
  `signature` varchar(255) NOT NULL,
  `kind` varchar(255) DEFAULT NULL,
  `dismissed_at` datetime(6) DEFAULT NULL,
  `reason` text DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `expires_at` datetime(6) DEFAULT NULL,
  `source` varchar(16) NOT NULL DEFAULT 'dismissed',
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_mrs_on_report_type_and_signature` (`report_type`,`signature`),
  KEY `index_mrs_on_signature` (`signature`),
  KEY `index_mrs_on_dismissed_at` (`dismissed_at`),
  KEY `index_maintenance_report_suppressions_on_expires_at` (`expires_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `maintenance_reports`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `maintenance_reports` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `report_type` varchar(255) NOT NULL,
  `data` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`data`)),
  `created_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `index_maintenance_reports_on_report_type` (`report_type`),
  KEY `index_maintenance_reports_on_created_at` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `memory_entities`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `memory_entities` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `name` varchar(255) DEFAULT NULL,
  `entity_type` varchar(255) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `memory_observations_count` int(11) DEFAULT NULL,
  `aliases` text DEFAULT NULL,
  `description` text DEFAULT NULL,
  `embedding` vector(768) NOT NULL DEFAULT VEC_FromText(concat('[',repeat('0,',767),'0]')),
  `embedded_at` datetime(6) DEFAULT NULL,
  `project_id` bigint(20) DEFAULT NULL,
  `project_scope` bigint(20) GENERATED ALWAYS AS (coalesce(`project_id`,0)) STORED,
  `cloud_allowed` tinyint(1) NOT NULL DEFAULT 0,
  `cloud_root` text DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_memory_entities_on_scope_name` (`project_scope`,`name`),
  KEY `index_memory_entities_on_entity_type` (`entity_type`),
  KEY `idx_memory_entities_embedded_at` (`embedded_at`),
  KEY `idx_memory_entities_project_type` (`project_id`,`entity_type`),
  FULLTEXT KEY `index_memory_entities_fulltext` (`name`,`aliases`),
  VECTOR KEY `idx_memory_entities_embedding` (`embedding`) `DISTANCE`='cosine',
  CONSTRAINT `fk_rails_c5169366bc` FOREIGN KEY (`project_id`) REFERENCES `memory_entities` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
/*!50003 SET @saved_cs_client      = @@character_set_client */ ;
/*!50003 SET @saved_cs_results     = @@character_set_results */ ;
/*!50003 SET @saved_col_connection = @@collation_connection */ ;
/*!50003 SET character_set_client  = utf8mb4 */ ;
/*!50003 SET character_set_results = utf8mb4 */ ;
/*!50003 SET collation_connection  = utf8mb4_uca1400_ai_ci */ ;
/*!50003 SET @saved_sql_mode       = @@sql_mode */ ;
/*!50003 SET sql_mode              = 'NO_AUTO_VALUE_ON_ZERO,STRICT_TRANS_TABLES,STRICT_ALL_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_AUTO_CREATE_USER,NO_ENGINE_SUBSTITUTION' */ ;
DELIMITER ;;
/*!50003 CREATE*/ /*!50017 DEFINER=`root`@`localhost`*/ /*!50003 TRIGGER trg_memory_entities_embedding_bi BEFORE INSERT ON memory_entities FOR EACH ROW SET NEW.embedding = IFNULL(NEW.embedding, VEC_FromText(CONCAT('[', REPEAT('0,', 767), '0]'))) */;;
DELIMITER ;
/*!50003 SET sql_mode              = @saved_sql_mode */ ;
/*!50003 SET character_set_client  = @saved_cs_client */ ;
/*!50003 SET character_set_results = @saved_cs_results */ ;
/*!50003 SET collation_connection  = @saved_col_connection */ ;
DROP TABLE IF EXISTS `memory_observations`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `memory_observations` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `content` text DEFAULT NULL,
  `memory_entity_id` bigint(20) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `embedding` vector(768) NOT NULL DEFAULT VEC_FromText(concat('[',repeat('0,',767),'0]')),
  `confidence` float DEFAULT NULL,
  `source` varchar(255) DEFAULT NULL,
  `valid_from` datetime(6) DEFAULT NULL,
  `valid_until` datetime(6) DEFAULT NULL,
  `tags` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL DEFAULT '[]' CHECK (json_valid(`tags`)),
  `status` varchar(255) NOT NULL DEFAULT 'active',
  `obsoleted_at` datetime(6) DEFAULT NULL,
  `obsolescence_reason` varchar(255) DEFAULT NULL,
  `superseded_by_id` bigint(20) DEFAULT NULL,
  `trust_score` float NOT NULL DEFAULT 0,
  `embedded_at` datetime(6) DEFAULT NULL,
  `perspective` varchar(16) DEFAULT NULL,
  `outdated_by_id` bigint(20) DEFAULT NULL,
  `keywords` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL DEFAULT '[]' CHECK (json_valid(`keywords`)),
  `keywords_at` datetime(6) DEFAULT NULL,
  `llm_keywords` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL DEFAULT '[]' CHECK (json_valid(`llm_keywords`)),
  `llm_keywords_at` datetime(6) DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `index_memory_observations_on_memory_entity_id` (`memory_entity_id`),
  KEY `index_memory_observations_on_source` (`source`),
  KEY `index_memory_observations_on_valid_from` (`valid_from`),
  KEY `index_memory_observations_on_valid_until` (`valid_until`),
  KEY `index_memory_observations_on_status` (`status`),
  KEY `index_memory_observations_on_memory_entity_id_and_status` (`memory_entity_id`,`status`),
  KEY `index_memory_observations_on_superseded_by_id` (`superseded_by_id`),
  KEY `index_memory_observations_on_trust_score` (`trust_score`),
  KEY `index_memory_observations_temporal_cover` (`status`,`memory_entity_id`,`valid_from`,`valid_until`,`created_at`),
  KEY `idx_memory_observations_embedded_at` (`embedded_at`),
  KEY `index_memory_observations_on_perspective` (`perspective`),
  KEY `index_memory_observations_on_outdated_by_id` (`outdated_by_id`),
  KEY `idx_memory_observations_keywords_at_status` (`keywords_at`,`status`),
  KEY `idx_memory_observations_llm_keywords_at_status` (`llm_keywords_at`,`status`),
  FULLTEXT KEY `index_memory_observations_fulltext` (`content`),
  VECTOR KEY `idx_memory_observations_embedding` (`embedding`) `DISTANCE`='cosine',
  CONSTRAINT `fk_rails_29fad01511` FOREIGN KEY (`outdated_by_id`) REFERENCES `memory_observations` (`id`) ON DELETE SET NULL,
  CONSTRAINT `fk_rails_59348732bc` FOREIGN KEY (`superseded_by_id`) REFERENCES `memory_observations` (`id`) ON DELETE SET NULL,
  CONSTRAINT `fk_rails_675e0d9a7a` FOREIGN KEY (`memory_entity_id`) REFERENCES `memory_entities` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
/*!50003 SET @saved_cs_client      = @@character_set_client */ ;
/*!50003 SET @saved_cs_results     = @@character_set_results */ ;
/*!50003 SET @saved_col_connection = @@collation_connection */ ;
/*!50003 SET character_set_client  = utf8mb4 */ ;
/*!50003 SET character_set_results = utf8mb4 */ ;
/*!50003 SET collation_connection  = utf8mb4_uca1400_ai_ci */ ;
/*!50003 SET @saved_sql_mode       = @@sql_mode */ ;
/*!50003 SET sql_mode              = 'NO_AUTO_VALUE_ON_ZERO,STRICT_TRANS_TABLES,STRICT_ALL_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_AUTO_CREATE_USER,NO_ENGINE_SUBSTITUTION' */ ;
DELIMITER ;;
/*!50003 CREATE*/ /*!50017 DEFINER=`root`@`localhost`*/ /*!50003 TRIGGER trg_memory_observations_embedding_bi BEFORE INSERT ON memory_observations FOR EACH ROW SET NEW.embedding = IFNULL(NEW.embedding, VEC_FromText(CONCAT('[', REPEAT('0,', 767), '0]'))) */;;
DELIMITER ;
/*!50003 SET sql_mode              = @saved_sql_mode */ ;
/*!50003 SET character_set_client  = @saved_cs_client */ ;
/*!50003 SET character_set_results = @saved_cs_results */ ;
/*!50003 SET collation_connection  = @saved_col_connection */ ;
DROP TABLE IF EXISTS `memory_relations`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `memory_relations` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `from_entity_id` bigint(20) NOT NULL,
  `to_entity_id` bigint(20) NOT NULL,
  `relation_type` varchar(255) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `weight` float DEFAULT NULL,
  `confidence` float DEFAULT NULL,
  `properties` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL DEFAULT '{}' CHECK (json_valid(`properties`)),
  `status` varchar(16) NOT NULL DEFAULT 'active',
  `ended_at` datetime(6) DEFAULT NULL,
  `ended_reason` varchar(255) DEFAULT NULL,
  `valid_from` datetime(6) DEFAULT NULL,
  `valid_until` datetime(6) DEFAULT NULL,
  `superseded_by_id` bigint(20) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_memory_relations_uniqueness` (`from_entity_id`,`to_entity_id`,`relation_type`),
  KEY `index_memory_relations_on_from_entity_id` (`from_entity_id`),
  KEY `index_memory_relations_on_relation_type` (`relation_type`),
  KEY `index_memory_relations_on_to_entity_id` (`to_entity_id`),
  KEY `index_memory_relations_on_superseded_by_id` (`superseded_by_id`),
  CONSTRAINT `fk_rails_4cb32e543a` FOREIGN KEY (`superseded_by_id`) REFERENCES `memory_relations` (`id`) ON DELETE SET NULL,
  CONSTRAINT `fk_rails_4ecabb48c2` FOREIGN KEY (`from_entity_id`) REFERENCES `memory_entities` (`id`),
  CONSTRAINT `fk_rails_6777b355f4` FOREIGN KEY (`to_entity_id`) REFERENCES `memory_entities` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `operation_progresses`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `operation_progresses` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `operation_id` varchar(255) NOT NULL,
  `operation_type` varchar(255) NOT NULL,
  `status` varchar(255) NOT NULL DEFAULT 'pending',
  `phase` varchar(255) DEFAULT NULL,
  `message` varchar(255) DEFAULT NULL,
  `current_count` bigint(20) NOT NULL DEFAULT 0,
  `total_count` bigint(20) NOT NULL DEFAULT 0,
  `percentage` decimal(5,1) NOT NULL DEFAULT 0.0,
  `counters` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`counters`)),
  `details` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`details`)),
  `started_at` datetime(6) DEFAULT NULL,
  `finished_at` datetime(6) DEFAULT NULL,
  `error_class` varchar(255) DEFAULT NULL,
  `error_message` text DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_operation_progresses_on_operation_id` (`operation_id`),
  KEY `index_operation_progresses_on_operation_type_and_status` (`operation_type`,`status`),
  KEY `index_operation_progresses_on_created_at` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `relation_type_mappings`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `relation_type_mappings` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `canonical_type` varchar(255) NOT NULL,
  `variant` varchar(255) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `description` varchar(500) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_relation_type_mappings_on_variant` (`variant`),
  KEY `index_relation_type_mappings_on_canonical_type` (`canonical_type`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `relation_verbs`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `relation_verbs` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `verb` varchar(24) NOT NULL,
  `shape` varchar(24) NOT NULL,
  `status` varchar(16) NOT NULL DEFAULT 'counting',
  `source` varchar(16) NOT NULL DEFAULT 'learned',
  `relation_type` varchar(255) DEFAULT NULL,
  `direction` varchar(8) DEFAULT NULL,
  `uses` int(11) NOT NULL DEFAULT 0,
  `pairs` int(11) NOT NULL DEFAULT 0,
  `holders` int(11) NOT NULL DEFAULT 0,
  `passive_uses` int(11) NOT NULL DEFAULT 0,
  `type_pairs` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`type_pairs`)),
  `example_observation_ids` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`example_observation_ids`)),
  `counted_at` datetime(6) DEFAULT NULL,
  `applied_count` int(11) NOT NULL DEFAULT 0,
  `reverted_count` int(11) NOT NULL DEFAULT 0,
  `resumed_at` datetime(6) DEFAULT NULL,
  `suggested_type` varchar(255) DEFAULT NULL,
  `suggested_direction` varchar(8) DEFAULT NULL,
  `suggested_similarity` float DEFAULT NULL,
  `suggested_from_verb` varchar(24) DEFAULT NULL,
  `confirmed_by` varchar(255) DEFAULT NULL,
  `confirmed_at` datetime(6) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_relation_verbs_on_verb_and_shape` (`verb`,`shape`),
  KEY `index_relation_verbs_on_status` (`status`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `saved_searches`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `saved_searches` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `name` varchar(80) NOT NULL,
  `params` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`params`)),
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_saved_searches_on_name` (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_uca1400_ai_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `schema_migrations`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `schema_migrations` (
  `version` varchar(255) NOT NULL,
  PRIMARY KEY (`version`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `settings`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `settings` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `var` varchar(255) NOT NULL,
  `value` text DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_settings_on_var` (`var`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `tool_invocations`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `tool_invocations` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `tool_name` varchar(255) NOT NULL,
  `client_id` varchar(255) NOT NULL,
  `outcome` varchar(255) NOT NULL,
  `error_class` varchar(255) DEFAULT NULL,
  `error_category` varchar(255) DEFAULT NULL,
  `duration_ms` int(11) NOT NULL,
  `result_size` int(11) DEFAULT NULL,
  `scope` varchar(255) DEFAULT NULL,
  `argument_keys` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`argument_keys`)),
  `created_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `index_tool_invocations_on_created_at` (`created_at`),
  KEY `index_tool_invocations_on_tool_name_and_created_at` (`tool_name`,`created_at`),
  KEY `index_tool_invocations_on_client_id_and_created_at` (`client_id`,`created_at`),
  KEY `index_tool_invocations_on_outcome_and_created_at` (`outcome`,`created_at`),
  KEY `index_tool_invocations_on_error_category_and_created_at` (`error_category`,`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `topic_assignments`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `topic_assignments` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `topic_label_id` bigint(20) NOT NULL,
  `memory_observation_id` bigint(20) DEFAULT NULL,
  `memory_entity_id` bigint(20) DEFAULT NULL,
  `source` varchar(16) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_topic_assignments_on_label_and_fact` (`topic_label_id`,`memory_observation_id`),
  UNIQUE KEY `index_topic_assignments_on_label_and_entity` (`topic_label_id`,`memory_entity_id`),
  KEY `index_topic_assignments_on_memory_observation_id` (`memory_observation_id`),
  KEY `index_topic_assignments_on_memory_entity_id` (`memory_entity_id`),
  CONSTRAINT `fk_rails_70726eae59` FOREIGN KEY (`memory_observation_id`) REFERENCES `memory_observations` (`id`) ON DELETE CASCADE,
  CONSTRAINT `fk_rails_99b0bd5b66` FOREIGN KEY (`topic_label_id`) REFERENCES `topic_labels` (`id`),
  CONSTRAINT `fk_rails_dac4e1a8d2` FOREIGN KEY (`memory_entity_id`) REFERENCES `memory_entities` (`id`) ON DELETE CASCADE,
  CONSTRAINT `topic_assignments_one_target` CHECK (`memory_observation_id` is null <> (`memory_entity_id` is null)),
  CONSTRAINT `topic_assignments_source` CHECK (`source` in ('pass','operator','agent'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `topic_labels`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `topic_labels` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `key` varchar(64) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL,
  `label` varchar(64) NOT NULL,
  `label_group` varchar(16) NOT NULL,
  `status` varchar(16) NOT NULL DEFAULT 'counting',
  `source` varchar(16) NOT NULL DEFAULT 'learned',
  `variant_of_id` bigint(20) DEFAULT NULL,
  `uses` int(11) NOT NULL DEFAULT 0,
  `holders` int(11) NOT NULL DEFAULT 0,
  `projects` int(11) NOT NULL DEFAULT 0,
  `own_project_ids` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`own_project_ids`)),
  `counted_at` datetime(6) DEFAULT NULL,
  `decided_by` varchar(255) DEFAULT NULL,
  `decided_at` datetime(6) DEFAULT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_topic_labels_on_key` (`key`),
  KEY `index_topic_labels_on_variant_of_id` (`variant_of_id`),
  KEY `index_topic_labels_on_label_group_and_status` (`label_group`,`status`),
  CONSTRAINT `fk_rails_ec359cf7d1` FOREIGN KEY (`variant_of_id`) REFERENCES `topic_labels` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
DROP TABLE IF EXISTS `topic_summaries`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `topic_summaries` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `memory_entity_id` bigint(20) NOT NULL,
  `topic_label_id` bigint(20) NOT NULL,
  `summary` varchar(450) NOT NULL,
  `facts_digest` varchar(64) NOT NULL,
  `summarized_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_topic_summaries_on_entity_and_label` (`memory_entity_id`,`topic_label_id`),
  KEY `index_topic_summaries_on_topic_label_id` (`topic_label_id`),
  CONSTRAINT `fk_rails_87895c1ce2` FOREIGN KEY (`topic_label_id`) REFERENCES `topic_labels` (`id`),
  CONSTRAINT `fk_rails_f25d80626c` FOREIGN KEY (`memory_entity_id`) REFERENCES `memory_entities` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;
/*!40103 SET TIME_ZONE=@OLD_TIME_ZONE */;

/*!40101 SET SQL_MODE=@OLD_SQL_MODE */;
/*!40014 SET FOREIGN_KEY_CHECKS=@OLD_FOREIGN_KEY_CHECKS */;
/*!40014 SET UNIQUE_CHECKS=@OLD_UNIQUE_CHECKS */;
/*!40101 SET CHARACTER_SET_CLIENT=@OLD_CHARACTER_SET_CLIENT */;
/*!40101 SET CHARACTER_SET_RESULTS=@OLD_CHARACTER_SET_RESULTS */;
/*!40101 SET COLLATION_CONNECTION=@OLD_COLLATION_CONNECTION */;
/*M!100616 SET NOTE_VERBOSITY=@OLD_NOTE_VERBOSITY */;

INSERT INTO `schema_migrations` (version) VALUES
('20261224190000'),
('20261224120000'),
('20261222120000'),
('20261221120000'),
('20261209120000'),
('20261208120100'),
('20261208120000'),
('20261204120000'),
('20261201120000'),
('20261124120000'),
('20261112120000'),
('20261110120000'),
('20261103160000'),
('20261103140000'),
('20261030120000'),
('20261029180000'),
('20261026213000'),
('20261026120100'),
('20261026120000'),
('20261019120000'),
('20261016120000'),
('20261013120000'),
('20261013110000'),
('20261012000001'),
('20261012000000'),
('20261009180000'),
('20261009000000'),
('20260917190000'),
('20260916173000'),
('20260916120000'),
('20260718180001'),
('20260718180000'),
('20260715160000'),
('20260715095315'),
('20260714171001'),
('20260714171000'),
('20260714155706'),
('20260714120100'),
('20260714120000'),
('20260710102000'),
('20260626120000'),
('20260624120000'),
('20260610130000'),
('20260610120000'),
('20260227122158'),
('20260227122157'),
('20260227122156'),
('20260227122155'),
('20260227122154'),
('20260227122153'),
('20260227122152'),
('20250802103116'),
('20250801132700'),
('20250613095029'),
('20250517212808'),
('20250517211743'),
('20250517211234'),
('20250517205110'),
('20250512102820'),
('20250512095346'),
('20250512095341'),
('20250512095340');

