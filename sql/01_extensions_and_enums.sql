-- =============================================================================
-- 01_extensions_and_enums.sql
-- ePRO-CTCAE Platform — PostgreSQL 16
-- Extensions, shared domains, and enumerated types.
-- Run order: 01 -> 02 -> 03 -> 04 -> 05 -> 06 -> 07 -> 08
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";   -- gen_random_uuid()
CREATE EXTENSION IF NOT EXISTS "btree_gist"; -- exclusion constraints on ranges
CREATE EXTENSION IF NOT EXISTS "pg_trgm";     -- trigram index on concept.display

CREATE SCHEMA IF NOT EXISTS epro_ctcae;
SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- Shared domains
-- A "coding" in FHIR is always (system, code, display). We store the three parts
-- as separate columns rather than a composite type so that they can be indexed
-- and joined against the terminology table independently.
-- -----------------------------------------------------------------------------
CREATE DOMAIN uri        AS TEXT CHECK (VALUE ~ '^[a-zA-Z][a-zA-Z0-9+.-]*:');
CREATE DOMAIN fhir_code  AS TEXT CHECK (char_length(VALUE) BETWEEN 1 AND 64);
CREATE DOMAIN fhir_id    AS TEXT CHECK (VALUE ~ '^[A-Za-z0-9\-\.]{1,64}$');

-- -----------------------------------------------------------------------------
-- Enumerated types
-- Values follow the FHIR R4 required value sets where one exists, so that the
-- database column maps one-to-one onto the resource element.
-- -----------------------------------------------------------------------------

-- FHIR: administrative-gender
CREATE TYPE administrative_gender AS ENUM ('male', 'female', 'other', 'unknown');

-- FHIR: event-status (used by Procedure)
CREATE TYPE procedure_status AS ENUM (
  'preparation', 'in-progress', 'not-done', 'on-hold',
  'stopped', 'completed', 'entered-in-error', 'unknown'
);

-- FHIR: medication-admin-status
CREATE TYPE medication_administration_status AS ENUM (
  'in-progress', 'not-done', 'on-hold', 'completed',
  'entered-in-error', 'stopped', 'unknown'
);

-- FHIR: condition-clinical
CREATE TYPE condition_clinical_status AS ENUM (
  'active', 'recurrence', 'relapse', 'inactive', 'remission', 'resolved'
);

-- FHIR: condition-ver-status
CREATE TYPE condition_verification_status AS ENUM (
  'unconfirmed', 'provisional', 'differential', 'confirmed',
  'refuted', 'entered-in-error'
);

-- FHIR: encounter-status
CREATE TYPE encounter_status AS ENUM (
  'planned', 'arrived', 'triaged', 'in-progress', 'onleave',
  'finished', 'cancelled', 'entered-in-error', 'unknown'
);

-- FHIR: publication-status (used by Questionnaire)
CREATE TYPE publication_status AS ENUM ('draft', 'active', 'retired', 'unknown');

-- FHIR: questionnaireresponse-status
CREATE TYPE questionnaire_response_status AS ENUM (
  'in-progress', 'completed', 'amended', 'entered-in-error', 'stopped'
);

-- FHIR: item-type (subset relevant to PRO-CTCAE instruments)
CREATE TYPE questionnaire_item_type AS ENUM (
  'group', 'display', 'boolean', 'decimal', 'integer',
  'date', 'dateTime', 'time', 'string', 'text', 'choice', 'quantity'
);

-- FHIR: observation-status
CREATE TYPE observation_status AS ENUM (
  'registered', 'preliminary', 'final', 'amended',
  'corrected', 'cancelled', 'entered-in-error', 'unknown'
);

-- FHIR: request-status (used by CarePlan and Task)
CREATE TYPE care_plan_status AS ENUM (
  'draft', 'active', 'on-hold', 'revoked', 'completed',
  'entered-in-error', 'unknown'
);

-- FHIR: task-status
CREATE TYPE task_status AS ENUM (
  'draft', 'requested', 'received', 'accepted', 'rejected', 'ready',
  'cancelled', 'in-progress', 'on-hold', 'failed', 'completed',
  'entered-in-error'
);

-- FHIR: consent-state-codes
CREATE TYPE consent_status AS ENUM (
  'draft', 'proposed', 'active', 'rejected', 'inactive', 'entered-in-error'
);

-- FHIR: audit-event-action
CREATE TYPE audit_action AS ENUM ('C', 'R', 'U', 'D', 'E');  -- Create/Read/Update/Delete/Execute

-- Platform-specific: which layer produced a clinical signal.
-- This distinction is the core safety property of the design — a deterministic
-- rule and a probabilistic model must never be presented as the same kind of
-- evidence to the clinician.
CREATE TYPE signal_source AS ENUM ('rule', 'model');

CREATE TYPE alert_severity AS ENUM ('info', 'low', 'moderate', 'high', 'critical');

CREATE TYPE alert_status AS ENUM (
  'new', 'acknowledged', 'actioned', 'dismissed', 'expired', 'superseded'
);

-- Monitoring milestone labels are stored as fhir_code rather than a fixed enum.
-- This allows different cancer types and treatment pathways to define their own
-- schedules (for example baseline, day7, cycle2, month3) without a schema change.
