-- MariaDB dump 10.19  Distrib 10.4.27-MariaDB, for osx10.10 (x86_64)
--
-- Host: localhost    Database: hec
-- ------------------------------------------------------
-- Server version	10.4.27-MariaDB

/*!40101 SET @OLD_CHARACTER_SET_CLIENT=@@CHARACTER_SET_CLIENT */;
/*!40101 SET @OLD_CHARACTER_SET_RESULTS=@@CHARACTER_SET_RESULTS */;
/*!40101 SET @OLD_COLLATION_CONNECTION=@@COLLATION_CONNECTION */;
/*!40101 SET NAMES utf8mb4 */;
/*!40103 SET @OLD_TIME_ZONE=@@TIME_ZONE */;
/*!40103 SET TIME_ZONE='+00:00' */;
/*!40014 SET @OLD_UNIQUE_CHECKS=@@UNIQUE_CHECKS, UNIQUE_CHECKS=0 */;
/*!40014 SET @OLD_FOREIGN_KEY_CHECKS=@@FOREIGN_KEY_CHECKS, FOREIGN_KEY_CHECKS=0 */;
/*!40101 SET @OLD_SQL_MODE=@@SQL_MODE, SQL_MODE='NO_AUTO_VALUE_ON_ZERO' */;
/*!40111 SET @OLD_SQL_NOTES=@@SQL_NOTES, SQL_NOTES=0 */;

--
-- Current Database: `hec`
--

CREATE DATABASE /*!32312 IF NOT EXISTS*/ `hec` /*!40100 DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci */;

USE `hec`;

--
-- Table structure for table `adherence`
--

DROP TABLE IF EXISTS `adherence`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `adherence` (
  `user_id` varchar(32) NOT NULL,
  `code` varchar(3) NOT NULL,
  `status` varchar(10) DEFAULT NULL,
  `prompt_action` varchar(10) DEFAULT NULL,
  `rolling_2wk_rate` double DEFAULT NULL,
  `weeks_tracked` int(11) DEFAULT NULL,
  `computed_at` datetime(6) NOT NULL,
  PRIMARY KEY (`user_id`,`code`),
  KEY `adherence_habit_fk` (`code`),
  CONSTRAINT `adherence_habit_fk` FOREIGN KEY (`code`) REFERENCES `habits` (`code`),
  CONSTRAINT `adherence_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `adherence`
--

LOCK TABLES `adherence` WRITE;
/*!40000 ALTER TABLE `adherence` DISABLE KEYS */;
/*!40000 ALTER TABLE `adherence` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `app_meta`
--

DROP TABLE IF EXISTS `app_meta`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `app_meta` (
  `meta_key` varchar(64) NOT NULL,
  `value` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`value`)),
  PRIMARY KEY (`meta_key`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `app_meta`
--

LOCK TABLES `app_meta` WRITE;
/*!40000 ALTER TABLE `app_meta` DISABLE KEYS */;
/*!40000 ALTER TABLE `app_meta` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `check_ins`
--

DROP TABLE IF EXISTS `check_ins`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `check_ins` (
  `user_id` varchar(32) NOT NULL,
  `code` varchar(3) NOT NULL,
  `date` date NOT NULL,
  `occurred_at` datetime(6) DEFAULT NULL,
  `state` varchar(10) NOT NULL,
  `co2_saved_kg` double DEFAULT NULL,
  PRIMARY KEY (`user_id`,`code`,`date`),
  KEY `check_ins_code_date_idx` (`code`,`date`),
  KEY `check_ins_user_date_idx` (`user_id`,`date`),
  CONSTRAINT `check_ins_habit_fk` FOREIGN KEY (`code`) REFERENCES `habits` (`code`),
  CONSTRAINT `check_ins_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE,
  CONSTRAINT `check_ins_state_chk` CHECK (`state` in ('done','partial'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `check_ins`
--

LOCK TABLES `check_ins` WRITE;
/*!40000 ALTER TABLE `check_ins` DISABLE KEYS */;
/*!40000 ALTER TABLE `check_ins` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `consent_log`
--

DROP TABLE IF EXISTS `consent_log`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `consent_log` (
  `id` bigint(20) NOT NULL AUTO_INCREMENT,
  `user_id` varchar(32) NOT NULL,
  `kind` varchar(40) NOT NULL,
  `value` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`value`)),
  `at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `consent_log_user_idx` (`user_id`,`id`),
  CONSTRAINT `consent_log_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `consent_log`
--

LOCK TABLES `consent_log` WRITE;
/*!40000 ALTER TABLE `consent_log` DISABLE KEYS */;
/*!40000 ALTER TABLE `consent_log` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `green_windows`
--

DROP TABLE IF EXISTS `green_windows`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `green_windows` (
  `date` date NOT NULL,
  `window_id` int(11) NOT NULL,
  `start_hour` tinyint(4) NOT NULL,
  `end_hour` tinyint(4) NOT NULL,
  `mean_grams_per_kwh` int(11) NOT NULL,
  `grid_status` varchar(10) DEFAULT NULL,
  PRIMARY KEY (`date`,`window_id`),
  CONSTRAINT `green_windows_day_fk` FOREIGN KEY (`date`) REFERENCES `grid_days` (`date`) ON DELETE CASCADE,
  CONSTRAINT `green_windows_start_chk` CHECK (`start_hour` between 0 and 23),
  CONSTRAINT `green_windows_end_chk` CHECK (`end_hour` between 1 and 24)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `green_windows`
--

LOCK TABLES `green_windows` WRITE;
/*!40000 ALTER TABLE `green_windows` DISABLE KEYS */;
/*!40000 ALTER TABLE `green_windows` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `grid_days`
--

DROP TABLE IF EXISTS `grid_days`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `grid_days` (
  `date` date NOT NULL,
  `kind` varchar(10) NOT NULL,
  `source` varchar(40) NOT NULL,
  `generated_at` datetime(6) DEFAULT NULL,
  `is_stale` tinyint(1) NOT NULL DEFAULT 0,
  PRIMARY KEY (`date`),
  CONSTRAINT `grid_days_kind_chk` CHECK (`kind` in ('actual','forecast','mixed'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `grid_days`
--

LOCK TABLES `grid_days` WRITE;
/*!40000 ALTER TABLE `grid_days` DISABLE KEYS */;
/*!40000 ALTER TABLE `grid_days` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `grid_hours`
--

DROP TABLE IF EXISTS `grid_hours`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `grid_hours` (
  `date` date NOT NULL,
  `hour` tinyint(4) NOT NULL,
  `grams_per_kwh` int(11) DEFAULT NULL,
  PRIMARY KEY (`date`,`hour`),
  CONSTRAINT `grid_hours_day_fk` FOREIGN KEY (`date`) REFERENCES `grid_days` (`date`) ON DELETE CASCADE,
  CONSTRAINT `grid_hours_hour_chk` CHECK (`hour` between 0 and 23)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `grid_hours`
--

LOCK TABLES `grid_hours` WRITE;
/*!40000 ALTER TABLE `grid_hours` DISABLE KEYS */;
/*!40000 ALTER TABLE `grid_hours` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `habits`
--

DROP TABLE IF EXISTS `habits`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `habits` (
  `code` varchar(3) NOT NULL,
  `title` varchar(120) NOT NULL,
  `short_name` varchar(40) NOT NULL,
  `category` varchar(10) NOT NULL,
  `topic` varchar(40) DEFAULT NULL,
  `effort` tinyint(4) DEFAULT NULL,
  `impact` tinyint(4) DEFAULT NULL,
  `metric` varchar(80) DEFAULT NULL,
  `pairs_with` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`pairs_with`)),
  `requires_appliance` varchar(20) DEFAULT NULL,
  `checkins_per_week` tinyint(4) NOT NULL DEFAULT 0,
  `r_habit_id` varchar(3) DEFAULT NULL,
  `catalogue_version` varchar(20) NOT NULL,
  PRIMARY KEY (`code`),
  UNIQUE KEY `r_habit_id` (`r_habit_id`),
  CONSTRAINT `habits_code_chk` CHECK (`code` regexp '^H[0-9]{2}$'),
  CONSTRAINT `habits_category_chk` CHECK (`category` in ('timing','reduction','one_time')),
  CONSTRAINT `habits_effort_chk` CHECK (`effort` between 1 and 3),
  CONSTRAINT `habits_impact_chk` CHECK (`impact` between 1 and 3)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `habits`
--

LOCK TABLES `habits` WRITE;
/*!40000 ALTER TABLE `habits` DISABLE KEYS */;
INSERT INTO `habits` VALUES ('H01','Run laundry in green hours','laundry','timing','laundry',2,NULL,'loads in green hours','[\"H12\"]','washer',1,'H01','2026-12-06'),('H02','Dishwasher in green hours','dishwasher','timing','dishwasher',1,NULL,'runs in green hours','[]','dishwasher',1,'H02','2026-12-06'),('H03','Charge devices in green hours','charging','timing','electronics',1,NULL,'charges in green hours','[]',NULL,7,'H03','2026-12-06'),('H04','Batch cooking','cooking','timing','cooking',NULL,NULL,'cooking sessions in green hours','[]','oven',1,NULL,'2026-12-06'),('H05','Lower the thermostat by 1°C','thermostat','reduction','heating',2,NULL,'days at the lower set point','[\"H07\"]',NULL,7,'H04','2026-12-06'),('H07','Stoßlüften instead of a tilted window','Stoßlüften','reduction','heating',2,NULL,'days aired with Stoßlüften','[\"H05\"]',NULL,7,'H06','2026-12-06'),('H08','Doors closed between heated and unheated rooms','doors','reduction','heating',NULL,NULL,'days with doors closed','[]',NULL,7,NULL,'2026-12-06'),('H09','Shorter showers','showers','reduction','hot water',3,NULL,'short showers','[]',NULL,7,'H07','2026-12-06'),('H12','Wash at 30°C, full loads','30°C wash','reduction','laundry',NULL,NULL,'full loads at 30°C','[\"H01\"]','washer',1,NULL,'2026-12-06'),('H14','Power strips off at night','power strips','reduction','electronics',1,NULL,'nights with strips off','[]',NULL,7,'H08','2026-12-06'),('H17','Swap remaining bulbs for LEDs','LEDs','one_time',NULL,1,NULL,NULL,'[]',NULL,0,'H09','2026-12-06'),('H18','Smart power strip or timer plug','timer plug','one_time',NULL,2,NULL,NULL,'[\"H14\"]',NULL,0,'H10','2026-12-06'),('H19','Check the fridge seals','fridge seals','one_time',NULL,NULL,NULL,NULL,'[]',NULL,0,NULL,'2026-12-06'),('H20','Bleed the radiators','radiators','one_time',NULL,2,NULL,NULL,'[]',NULL,0,'H11','2026-12-06'),('H21','Choose a green electricity tariff','green tariff','one_time',NULL,NULL,NULL,NULL,'[]',NULL,0,NULL,'2026-12-06'),('H22','Agree on a WG energy agreement','WG agreement','one_time',NULL,1,NULL,NULL,'[]',NULL,0,'H12','2026-12-06');
/*!40000 ALTER TABLE `habits` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `profiles`
--

DROP TABLE IF EXISTS `profiles`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `profiles` (
  `user_id` varchar(32) NOT NULL,
  `household_size` tinyint(4) NOT NULL,
  `flat_size` varchar(10) NOT NULL,
  `postcode_region` char(2) DEFAULT NULL,
  `yearly_kwh` double DEFAULT NULL,
  `hot_water` varchar(20) NOT NULL,
  `shower_duration` varchar(10) NOT NULL,
  `heating` varchar(20) NOT NULL,
  `appliances` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`appliances`)),
  `laundry_loads_per_week` tinyint(4) DEFAULT NULL,
  `dishwasher_runs_per_week` tinyint(4) DEFAULT NULL,
  `home_slots` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`home_slots`)),
  `washer_has_delay_timer` tinyint(1) NOT NULL DEFAULT 0,
  `focus_areas` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(`focus_areas`)),
  `nudge_frequency` varchar(20) NOT NULL,
  `created_on` date NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`user_id`),
  CONSTRAINT `profiles_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE,
  CONSTRAINT `profiles_household_chk` CHECK (`household_size` between 1 and 6),
  CONSTRAINT `profiles_flat_size_chk` CHECK (`flat_size` in ('under_50','50_to_80','80_to_110','over_110')),
  CONSTRAINT `profiles_kwh_chk` CHECK (`yearly_kwh` > 0),
  CONSTRAINT `profiles_hot_water_chk` CHECK (`hot_water` in ('central_boiler','electric_instant','electric_tank','not_sure')),
  CONSTRAINT `profiles_shower_chk` CHECK (`shower_duration` in ('under_5','5_to_10','over_10')),
  CONSTRAINT `profiles_heating_chk` CHECK (`heating` in ('gas_central','district','electric_heaters','heat_pump')),
  CONSTRAINT `profiles_laundry_chk` CHECK (`laundry_loads_per_week` between 0 and 14),
  CONSTRAINT `profiles_dish_chk` CHECK (`dishwasher_runs_per_week` between 0 and 14),
  CONSTRAINT `profiles_nudge_chk` CHECK (`nudge_frequency` in ('weekly','few_times_a_week','daily'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `profiles`
--

LOCK TABLES `profiles` WRITE;
/*!40000 ALTER TABLE `profiles` DISABLE KEYS */;
/*!40000 ALTER TABLE `profiles` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `quick_wins`
--

DROP TABLE IF EXISTS `quick_wins`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `quick_wins` (
  `user_id` varchar(32) NOT NULL,
  `code` varchar(3) NOT NULL,
  `done_at` date NOT NULL,
  PRIMARY KEY (`user_id`,`code`),
  KEY `quick_wins_habit_fk` (`code`),
  CONSTRAINT `quick_wins_habit_fk` FOREIGN KEY (`code`) REFERENCES `habits` (`code`),
  CONSTRAINT `quick_wins_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `quick_wins`
--

LOCK TABLES `quick_wins` WRITE;
/*!40000 ALTER TABLE `quick_wins` DISABLE KEYS */;
/*!40000 ALTER TABLE `quick_wins` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `recommendation_items`
--

DROP TABLE IF EXISTS `recommendation_items`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `recommendation_items` (
  `user_id` varchar(32) NOT NULL,
  `position` smallint(6) NOT NULL,
  `code` varchar(3) NOT NULL,
  `relevance` double DEFAULT NULL,
  `co2_kg_per_year` double DEFAULT NULL,
  `why_this` text DEFAULT NULL,
  PRIMARY KEY (`user_id`,`position`),
  KEY `rec_items_habit_fk` (`code`),
  CONSTRAINT `rec_items_habit_fk` FOREIGN KEY (`code`) REFERENCES `habits` (`code`),
  CONSTRAINT `rec_items_rec_fk` FOREIGN KEY (`user_id`) REFERENCES `recommendations` (`user_id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `recommendation_items`
--

LOCK TABLES `recommendation_items` WRITE;
/*!40000 ALTER TABLE `recommendation_items` DISABLE KEYS */;
/*!40000 ALTER TABLE `recommendation_items` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `recommendations`
--

DROP TABLE IF EXISTS `recommendations`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `recommendations` (
  `user_id` varchar(32) NOT NULL,
  `model_source` varchar(60) DEFAULT NULL,
  `forecast_source` varchar(60) DEFAULT NULL,
  `fallback` tinyint(1) NOT NULL,
  `computed_at` datetime(6) NOT NULL,
  PRIMARY KEY (`user_id`),
  CONSTRAINT `recommendations_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `recommendations`
--

LOCK TABLES `recommendations` WRITE;
/*!40000 ALTER TABLE `recommendations` DISABLE KEYS */;
/*!40000 ALTER TABLE `recommendations` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `refresh_tokens`
--

DROP TABLE IF EXISTS `refresh_tokens`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `refresh_tokens` (
  `token_hash` char(64) NOT NULL,
  `user_id` varchar(32) NOT NULL,
  `expires_at` datetime(6) NOT NULL,
  `revoked` tinyint(1) NOT NULL DEFAULT 0,
  PRIMARY KEY (`token_hash`),
  KEY `refresh_tokens_user_idx` (`user_id`),
  CONSTRAINT `refresh_tokens_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `refresh_tokens`
--

LOCK TABLES `refresh_tokens` WRITE;
/*!40000 ALTER TABLE `refresh_tokens` DISABLE KEYS */;
/*!40000 ALTER TABLE `refresh_tokens` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `schema_migrations`
--

DROP TABLE IF EXISTS `schema_migrations`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `schema_migrations` (
  `name` varchar(255) NOT NULL,
  `applied_at` datetime(6) NOT NULL DEFAULT current_timestamp(6),
  PRIMARY KEY (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `schema_migrations`
--

LOCK TABLES `schema_migrations` WRITE;
/*!40000 ALTER TABLE `schema_migrations` DISABLE KEYS */;
INSERT INTO `schema_migrations` VALUES ('001_init.sql','2026-12-11 10:14:49.750100');
/*!40000 ALTER TABLE `schema_migrations` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `settings`
--

DROP TABLE IF EXISTS `settings`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `settings` (
  `user_id` varchar(32) NOT NULL,
  `share_progress_with_wg` tinyint(1) NOT NULL DEFAULT 1,
  `improve_recommendations` tinyint(1) NOT NULL DEFAULT 0,
  `reminders` tinyint(1) NOT NULL DEFAULT 1,
  PRIMARY KEY (`user_id`),
  CONSTRAINT `settings_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `settings`
--

LOCK TABLES `settings` WRITE;
/*!40000 ALTER TABLE `settings` DISABLE KEYS */;
/*!40000 ALTER TABLE `settings` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `user_habits`
--

DROP TABLE IF EXISTS `user_habits`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `user_habits` (
  `user_id` varchar(32) NOT NULL,
  `code` varchar(3) NOT NULL,
  `status` varchar(10) NOT NULL,
  `started_on` date DEFAULT NULL,
  `dismissed_until` date DEFAULT NULL,
  `co2_kg_per_year` double DEFAULT NULL,
  PRIMARY KEY (`user_id`,`code`),
  KEY `user_habits_habit_fk` (`code`),
  CONSTRAINT `user_habits_habit_fk` FOREIGN KEY (`code`) REFERENCES `habits` (`code`),
  CONSTRAINT `user_habits_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE,
  CONSTRAINT `user_habits_status_chk` CHECK (`status` in ('active','automatic','dismissed'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `user_habits`
--

LOCK TABLES `user_habits` WRITE;
/*!40000 ALTER TABLE `user_habits` DISABLE KEYS */;
/*!40000 ALTER TABLE `user_habits` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `users`
--

DROP TABLE IF EXISTS `users`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `users` (
  `id` varchar(32) NOT NULL,
  `name` varchar(50) NOT NULL,
  `email` varchar(254) NOT NULL,
  `password_hash` varchar(255) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  `terms_version` varchar(20) NOT NULL,
  `consent_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `users_email_key` (`email`),
  CONSTRAINT `users_name_chk` CHECK (char_length(`name`) between 1 and 50)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `users`
--

LOCK TABLES `users` WRITE;
/*!40000 ALTER TABLE `users` DISABLE KEYS */;
/*!40000 ALTER TABLE `users` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `wg_agreement_rules`
--

DROP TABLE IF EXISTS `wg_agreement_rules`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `wg_agreement_rules` (
  `wg_id` varchar(32) NOT NULL,
  `position` smallint(6) NOT NULL,
  `rule_text` varchar(200) NOT NULL,
  `habit_code` varchar(3) DEFAULT NULL,
  PRIMARY KEY (`wg_id`,`position`),
  KEY `wg_rules_habit_fk` (`habit_code`),
  CONSTRAINT `wg_rules_habit_fk` FOREIGN KEY (`habit_code`) REFERENCES `habits` (`code`),
  CONSTRAINT `wg_rules_wg_fk` FOREIGN KEY (`wg_id`) REFERENCES `wgs` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `wg_agreement_rules`
--

LOCK TABLES `wg_agreement_rules` WRITE;
/*!40000 ALTER TABLE `wg_agreement_rules` DISABLE KEYS */;
/*!40000 ALTER TABLE `wg_agreement_rules` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `wg_agreement_signatures`
--

DROP TABLE IF EXISTS `wg_agreement_signatures`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `wg_agreement_signatures` (
  `wg_id` varchar(32) NOT NULL,
  `user_id` varchar(32) NOT NULL,
  `position` int(11) NOT NULL,
  PRIMARY KEY (`wg_id`,`user_id`),
  KEY `wg_sign_user_fk` (`user_id`),
  CONSTRAINT `wg_sign_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE,
  CONSTRAINT `wg_sign_wg_fk` FOREIGN KEY (`wg_id`) REFERENCES `wgs` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `wg_agreement_signatures`
--

LOCK TABLES `wg_agreement_signatures` WRITE;
/*!40000 ALTER TABLE `wg_agreement_signatures` DISABLE KEYS */;
/*!40000 ALTER TABLE `wg_agreement_signatures` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `wg_challenges`
--

DROP TABLE IF EXISTS `wg_challenges`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `wg_challenges` (
  `wg_id` varchar(32) NOT NULL,
  `month` char(7) NOT NULL,
  `habit_code` varchar(3) NOT NULL,
  `goal` int(11) NOT NULL,
  PRIMARY KEY (`wg_id`,`month`),
  KEY `wg_challenges_habit_fk` (`habit_code`),
  CONSTRAINT `wg_challenges_habit_fk` FOREIGN KEY (`habit_code`) REFERENCES `habits` (`code`),
  CONSTRAINT `wg_challenges_wg_fk` FOREIGN KEY (`wg_id`) REFERENCES `wgs` (`id`) ON DELETE CASCADE,
  CONSTRAINT `wg_challenges_goal_chk` CHECK (`goal` > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `wg_challenges`
--

LOCK TABLES `wg_challenges` WRITE;
/*!40000 ALTER TABLE `wg_challenges` DISABLE KEYS */;
/*!40000 ALTER TABLE `wg_challenges` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `wg_members`
--

DROP TABLE IF EXISTS `wg_members`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `wg_members` (
  `user_id` varchar(32) NOT NULL,
  `wg_id` varchar(32) NOT NULL,
  `joined_at` datetime(6) NOT NULL,
  `seq` bigint(20) NOT NULL,
  `avatar_color` varchar(12) NOT NULL,
  PRIMARY KEY (`user_id`),
  KEY `wg_members_wg_idx` (`wg_id`,`joined_at`,`seq`),
  CONSTRAINT `wg_members_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE CASCADE,
  CONSTRAINT `wg_members_wg_fk` FOREIGN KEY (`wg_id`) REFERENCES `wgs` (`id`) ON DELETE CASCADE,
  CONSTRAINT `wg_members_color_chk` CHECK (`avatar_color` in ('green_soft','lime','card'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `wg_members`
--

LOCK TABLES `wg_members` WRITE;
/*!40000 ALTER TABLE `wg_members` DISABLE KEYS */;
/*!40000 ALTER TABLE `wg_members` ENABLE KEYS */;
UNLOCK TABLES;

--
-- Table structure for table `wgs`
--

DROP TABLE IF EXISTS `wgs`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8 */;
CREATE TABLE `wgs` (
  `id` varchar(32) NOT NULL,
  `name` varchar(50) NOT NULL,
  `invite_code` varchar(20) NOT NULL,
  `joined_count` int(11) NOT NULL DEFAULT 0,
  `created_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `wgs_invite_key` (`invite_code`),
  CONSTRAINT `wgs_invite_chk` CHECK (`invite_code` regexp '^[A-Z]+-[0-9]{2}$'),
  CONSTRAINT `wgs_name_chk` CHECK (char_length(`name`) between 1 and 50)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `wgs`
--

LOCK TABLES `wgs` WRITE;
/*!40000 ALTER TABLE `wgs` DISABLE KEYS */;
/*!40000 ALTER TABLE `wgs` ENABLE KEYS */;
UNLOCK TABLES;
/*!40103 SET TIME_ZONE=@OLD_TIME_ZONE */;

/*!40101 SET SQL_MODE=@OLD_SQL_MODE */;
/*!40014 SET FOREIGN_KEY_CHECKS=@OLD_FOREIGN_KEY_CHECKS */;
/*!40014 SET UNIQUE_CHECKS=@OLD_UNIQUE_CHECKS */;
/*!40101 SET CHARACTER_SET_CLIENT=@OLD_CHARACTER_SET_CLIENT */;
/*!40101 SET CHARACTER_SET_RESULTS=@OLD_CHARACTER_SET_RESULTS */;
/*!40101 SET COLLATION_CONNECTION=@OLD_COLLATION_CONNECTION */;
/*!40111 SET SQL_NOTES=@OLD_SQL_NOTES */;

-- Dump completed
