-- =============================================================================
-- 02_core_clinical.sql
-- Terminology support + Patient, Encounter, Condition, Procedure, MedicationAdministration.
-- =============================================================================

SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- Terminology
-- One row per concept actually used by the platform. Codes are NOT free text:
-- every coded column elsewhere in the schema references this table so that the
-- code system is explicit and the display string stays consistent.
-- -----------------------------------------------------------------------------
CREATE TABLE code_system (
  id            SMALLSERIAL PRIMARY KEY,
  url           uri         NOT NULL UNIQUE,   -- canonical FHIR system URI
  name          TEXT        NOT NULL,          -- 'SNOMED CT-AU', 'LOINC', 'UCUM'
  version       TEXT,
  description   TEXT
);

CREATE TABLE concept (
  id             BIGSERIAL PRIMARY KEY,
  code_system_id SMALLINT  NOT NULL REFERENCES code_system(id),
  code           fhir_code NOT NULL,
  display        TEXT      NOT NULL,
  is_active      BOOLEAN   NOT NULL DEFAULT TRUE,
  UNIQUE (code_system_id, code)
);

CREATE INDEX idx_concept_display_trgm ON concept USING gin (display gin_trgm_ops);

-- -----------------------------------------------------------------------------
-- Organisation and practitioner
-- Minimal: the platform does not own identity management, it mirrors the EHR.
-- -----------------------------------------------------------------------------
CREATE TABLE organization (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id      fhir_id UNIQUE,
  name         TEXT NOT NULL,
  hpi_o        TEXT UNIQUE,             -- AU Healthcare Provider Identifier (Organisation)
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE practitioner (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id       fhir_id UNIQUE,
  hpi_i         TEXT UNIQUE,            -- AU Healthcare Provider Identifier (Individual)
  family_name   TEXT NOT NULL,
  given_name    TEXT NOT NULL,
  role_display  TEXT,                   -- 'Surgical oncologist', 'Cancer nurse coordinator'
  organization_id UUID REFERENCES organization(id),
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- -----------------------------------------------------------------------------
-- Patient
-- Identifying data is kept in this table only. Every downstream table refers to
-- patient_id, so a de-identified export is produced by excluding this one table.
-- -----------------------------------------------------------------------------
CREATE TABLE patient (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id          fhir_id UNIQUE,
  ihi              TEXT UNIQUE,          -- AU Individual Healthcare Identifier (16 digits)
  mrn              TEXT,                 -- local medical record number
  mrn_assigner_id  UUID REFERENCES organization(id),
  family_name      TEXT NOT NULL,
  given_name       TEXT NOT NULL,
  birth_date       DATE NOT NULL,
  gender           administrative_gender NOT NULL DEFAULT 'unknown',
  preferred_language TEXT,               -- BCP-47 tag, drives questionnaire rendering
  mobile_phone     TEXT,
  email            TEXT,
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (mrn, mrn_assigner_id)
);

COMMENT ON TABLE patient IS
  'Directly identifying data. Access is restricted to the clinical role; the '
  'research export view joins on id only and never selects from this table.';

-- Which clinicians are responsible for which patient. Drives the care team
-- dashboard and determines who receives an alert.
CREATE TABLE care_team_member (
  patient_id      UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  practitioner_id UUID NOT NULL REFERENCES practitioner(id),
  role_display    TEXT NOT NULL,
  is_primary      BOOLEAN NOT NULL DEFAULT FALSE,
  period_start    DATE NOT NULL DEFAULT CURRENT_DATE,
  period_end      DATE,
  PRIMARY KEY (patient_id, practitioner_id, period_start),
  CHECK (period_end IS NULL OR period_end >= period_start)
);

-- Only one primary clinician per patient at any one time.
CREATE UNIQUE INDEX idx_care_team_one_primary
  ON care_team_member (patient_id)
  WHERE is_primary AND period_end IS NULL;

-- -----------------------------------------------------------------------------
-- Encounter — the oncology care context an activity belongs to.
-- -----------------------------------------------------------------------------
CREATE TABLE encounter (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id        fhir_id UNIQUE,
  patient_id     UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  status         encounter_status NOT NULL,
  class_code     fhir_code NOT NULL,      -- 'IMP' inpatient, 'AMB' ambulatory, 'VR' virtual
  type_concept_id BIGINT REFERENCES concept(id),
  period_start   TIMESTAMPTZ NOT NULL,
  period_end     TIMESTAMPTZ,
  organization_id UUID REFERENCES organization(id),
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (period_end IS NULL OR period_end >= period_start)
);

CREATE INDEX idx_encounter_patient ON encounter (patient_id, period_start DESC);

-- -----------------------------------------------------------------------------
-- Condition — the cancer diagnosis. Coded with SNOMED CT-AU.
-- -----------------------------------------------------------------------------
CREATE TABLE condition (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id               fhir_id UNIQUE,
  patient_id            UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  encounter_id          UUID REFERENCES encounter(id),
  code_concept_id       BIGINT NOT NULL REFERENCES concept(id),  -- SNOMED CT-AU
  body_site_concept_id  BIGINT REFERENCES concept(id),
  clinical_status       condition_clinical_status NOT NULL DEFAULT 'active',
  verification_status   condition_verification_status NOT NULL DEFAULT 'confirmed',
  stage_summary         TEXT,               -- e.g. 'pT3 pN1 M0'
  onset_date            DATE,
  recorded_date         DATE NOT NULL DEFAULT CURRENT_DATE,
  recorder_id           UUID REFERENCES practitioner(id),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_condition_patient ON condition (patient_id, clinical_status);

-- -----------------------------------------------------------------------------
-- Procedure — procedural treatment context such as surgery. Procedures can be
-- linked to a monitoring CarePlan, but they do not define the monitoring clock.
-- CarePlan.period_start is the generic Day 0 for scheduling.
-- -----------------------------------------------------------------------------
CREATE TABLE clinical_procedure (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id              fhir_id UNIQUE,
  patient_id           UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  encounter_id         UUID REFERENCES encounter(id),
  condition_id         UUID REFERENCES condition(id),   -- Procedure.reasonReference
  code_concept_id      BIGINT NOT NULL REFERENCES concept(id),  -- SNOMED CT-AU
  body_site_concept_id BIGINT REFERENCES concept(id),
  status               procedure_status NOT NULL DEFAULT 'completed',
  performed_start      TIMESTAMPTZ NOT NULL,
  performed_end        TIMESTAMPTZ,
  performer_id         UUID REFERENCES practitioner(id),
  outcome_note         TEXT,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (performed_end IS NULL OR performed_end >= performed_start)
);

CREATE INDEX idx_procedure_patient ON clinical_procedure (patient_id, performed_start DESC);

COMMENT ON COLUMN clinical_procedure.performed_start IS
  'Start time of the clinical procedure. A procedure may provide treatment '
  'context for a monitoring CarePlan, but CarePlan.period_start defines the '
  'pathway scheduling origin.';


-- -----------------------------------------------------------------------------
-- MedicationAdministration — systemic treatment context such as chemotherapy.
-- This is deliberately lightweight: the platform stores only treatment exposure
-- needed to interpret symptom trajectories and does not replace the EHR medication
-- record. Medication, route and reason are represented using coded concepts.
-- -----------------------------------------------------------------------------
CREATE TABLE medication_administration (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id               fhir_id UNIQUE,
  patient_id            UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  encounter_id          UUID REFERENCES encounter(id),
  condition_id          UUID REFERENCES condition(id),
  medication_concept_id BIGINT NOT NULL REFERENCES concept(id),
  status                medication_administration_status NOT NULL DEFAULT 'completed',
  effective_start       TIMESTAMPTZ NOT NULL,
  effective_end         TIMESTAMPTZ,
  performer_id          UUID REFERENCES practitioner(id),
  route_concept_id      BIGINT REFERENCES concept(id),
  dose_value            NUMERIC(12,4),
  dose_unit_ucum        TEXT,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (effective_end IS NULL OR effective_end >= effective_start)
);

CREATE INDEX idx_med_admin_patient
  ON medication_administration (patient_id, effective_start DESC);

COMMENT ON TABLE medication_administration IS
  'Selected systemic treatment exposure imported from the EHR to provide '
  'clinical context for longitudinal symptom interpretation.';
