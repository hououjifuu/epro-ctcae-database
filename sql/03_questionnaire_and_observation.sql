-- =============================================================================
-- 03_questionnaire_and_observation.sql
-- Questionnaire (with SDC logic), QuestionnaireResponse, Observation.
-- This is where the PRO-CTCAE instrument lives.
-- =============================================================================

SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- Questionnaire — the instrument definition, versioned.
-- A Questionnaire is never edited in place once active: a change produces a new
-- row with a new version, because responses must remain interpretable against
-- the exact item set the patient was shown.
-- -----------------------------------------------------------------------------
CREATE TABLE questionnaire (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id        fhir_id UNIQUE,
  url            uri NOT NULL,             -- canonical identifier
  version        TEXT NOT NULL,
  name           TEXT NOT NULL,            -- machine name
  title          TEXT NOT NULL,            -- 'PRO-CTCAE symptom monitoring core set'
  status         publication_status NOT NULL DEFAULT 'draft',
  instrument_family TEXT,                  -- 'PRO-CTCAE', 'EORTC QLQ-C30', 'PROMIS'
  subject_type   TEXT NOT NULL DEFAULT 'Patient',
  language       TEXT NOT NULL DEFAULT 'en-AU',
  publisher      TEXT,
  copyright_note TEXT,                     -- PRO-CTCAE is NCI-held; record permission here
  effective_date DATE,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (url, version)
);

-- Only one active version of a given canonical URL at a time.
CREATE UNIQUE INDEX idx_questionnaire_one_active
  ON questionnaire (url) WHERE status = 'active';

-- -----------------------------------------------------------------------------
-- Questionnaire items — the questions, as an adjacency list.
-- SDC logic (enableWhen, calculatedExpression) is stored HERE, not in the
-- application, so the interpretive behaviour of the instrument is queryable
-- and auditable.
-- -----------------------------------------------------------------------------
CREATE TABLE questionnaire_item (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  questionnaire_id   UUID NOT NULL REFERENCES questionnaire(id) ON DELETE CASCADE,
  parent_item_id     UUID REFERENCES questionnaire_item(id) ON DELETE CASCADE,
  link_id            TEXT NOT NULL,        -- stable within the questionnaire
  sequence_no        INTEGER NOT NULL,
  item_type          questionnaire_item_type NOT NULL,
  prompt_text        TEXT NOT NULL,
  is_required        BOOLEAN NOT NULL DEFAULT FALSE,
  repeats            BOOLEAN NOT NULL DEFAULT FALSE,
  code_concept_id    BIGINT REFERENCES concept(id),  -- PRO-CTCAE item identifier
  answer_option_set_id UUID,               -- FK added below, after the set table
  -- SDC extensions -----------------------------------------------------------
  enable_when_expr   TEXT,                 -- FHIRPath: show this item only if true
  enable_behavior    TEXT CHECK (enable_behavior IN ('all', 'any')),
  calculated_expr    TEXT,                 -- FHIRPath: derived score for this item
  initial_expr       TEXT,                 -- FHIRPath: pre-populate from EHR
  UNIQUE (questionnaire_id, link_id),
  UNIQUE (questionnaire_id, parent_item_id, sequence_no)
);

COMMENT ON COLUMN questionnaire_item.calculated_expr IS
  'SDC calculatedExpression. Scoring lives with the instrument definition, not '
  'in application code — this is the computable-knowledge requirement.';

-- -----------------------------------------------------------------------------
-- Answer option sets — reusable, because PRO-CTCAE uses a small fixed set of
-- response scales (frequency, severity, interference) across many items.
-- -----------------------------------------------------------------------------
CREATE TABLE answer_option_set (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name        TEXT NOT NULL UNIQUE,   -- 'PRO-CTCAE frequency', 'PRO-CTCAE severity'
  description TEXT
);

CREATE TABLE answer_option (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  answer_option_set_id  UUID NOT NULL REFERENCES answer_option_set(id) ON DELETE CASCADE,
  sequence_no           INTEGER NOT NULL,
  display_text          TEXT NOT NULL,      -- 'Never', 'Rarely', 'Occasionally'...
  ordinal_value         SMALLINT NOT NULL,  -- 0..4, the value used in scoring
  code_concept_id       BIGINT REFERENCES concept(id),
  UNIQUE (answer_option_set_id, sequence_no),
  UNIQUE (answer_option_set_id, ordinal_value)
);

ALTER TABLE questionnaire_item
  ADD CONSTRAINT fk_item_option_set
  FOREIGN KEY (answer_option_set_id) REFERENCES answer_option_set(id);

-- -----------------------------------------------------------------------------
-- QuestionnaireResponse — one submission by one patient.
-- -----------------------------------------------------------------------------
CREATE TABLE questionnaire_response (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id            fhir_id UNIQUE,
  questionnaire_id   UUID NOT NULL REFERENCES questionnaire(id),
  patient_id         UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  encounter_id       UUID REFERENCES encounter(id),
  task_id            UUID,                  -- FK added in 04 (the scheduled check-in)
  status             questionnaire_response_status NOT NULL DEFAULT 'in-progress',
  milestone          fhir_code NOT NULL DEFAULT 'ad-hoc',
  pathway_day        INTEGER,               -- days since CarePlan.period_start
  authored_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  submitted_at       TIMESTAMPTZ,
  source_device      TEXT,                  -- 'pwa-ios', 'pwa-android', 'clinic-tablet'
  completion_seconds INTEGER,               -- response-burden metric
  is_proxy_completed BOOLEAN NOT NULL DEFAULT FALSE,
  free_text_note     TEXT,                  -- patient's own words
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (status <> 'completed' OR submitted_at IS NOT NULL)
);

CREATE INDEX idx_qr_patient_time ON questionnaire_response (patient_id, authored_at DESC);
CREATE INDEX idx_qr_status ON questionnaire_response (status) WHERE status = 'in-progress';

-- -----------------------------------------------------------------------------
-- Response items — the raw answers, exactly as the patient gave them.
-- Never overwritten. A correction creates a new response with status 'amended'.
-- -----------------------------------------------------------------------------
CREATE TABLE questionnaire_response_item (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  questionnaire_response_id UUID NOT NULL
                              REFERENCES questionnaire_response(id) ON DELETE CASCADE,
  questionnaire_item_id     UUID NOT NULL REFERENCES questionnaire_item(id),
  link_id                   TEXT NOT NULL,   -- denormalised for export convenience
  -- Exactly one of the value columns is populated, per the item_type.
  value_boolean   BOOLEAN,
  value_integer   INTEGER,
  value_decimal   NUMERIC(12,4),
  value_string    TEXT,
  value_date      DATE,
  value_datetime  TIMESTAMPTZ,
  answer_option_id UUID REFERENCES answer_option(id),
  ordinal_value   SMALLINT,                 -- copied from answer_option for fast scoring
  answered_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (questionnaire_response_id, questionnaire_item_id),
  CHECK (
    (value_boolean  IS NOT NULL)::int +
    (value_integer  IS NOT NULL)::int +
    (value_decimal  IS NOT NULL)::int +
    (value_string   IS NOT NULL)::int +
    (value_date     IS NOT NULL)::int +
    (value_datetime IS NOT NULL)::int +
    (answer_option_id IS NOT NULL)::int = 1
  )
);

CREATE INDEX idx_qri_response ON questionnaire_response_item (questionnaire_response_id);

-- -----------------------------------------------------------------------------
-- Observation — the scored, coded result written back to the EHR.
-- The QuestionnaireResponse is the patient's answer; the Observation is the
-- clinically interpretable value derived from it. Both are kept.
-- -----------------------------------------------------------------------------
CREATE TABLE observation (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id                   fhir_id UNIQUE,
  patient_id                UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  encounter_id              UUID REFERENCES encounter(id),
  questionnaire_response_id UUID REFERENCES questionnaire_response(id),
  derived_from_item_id      UUID REFERENCES questionnaire_item(id),
  status                    observation_status NOT NULL DEFAULT 'final',
  category_code             fhir_code NOT NULL DEFAULT 'survey', -- 'survey' | 'vital-signs' | 'laboratory'
  code_concept_id           BIGINT NOT NULL REFERENCES concept(id),  -- LOINC
  -- value[x]
  value_quantity            NUMERIC(12,4),
  value_unit_ucum           TEXT,                 -- UCUM code, e.g. 'Cel', '{score}'
  value_concept_id          BIGINT REFERENCES concept(id),
  value_boolean             BOOLEAN,
  value_string              TEXT,
  -- interpretation
  interpretation_code       fhir_code,            -- 'N' normal, 'H' high, 'A' abnormal
  reference_range_low       NUMERIC(12,4),
  reference_range_high      NUMERIC(12,4),
  effective_at              TIMESTAMPTZ NOT NULL,
  issued_at                 TIMESTAMPTZ NOT NULL DEFAULT now(),
  pathway_day               INTEGER,
  created_at                TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- The workhorse index: trajectory queries pull one symptom over time for one patient.
CREATE INDEX idx_observation_trajectory
  ON observation (patient_id, code_concept_id, effective_at DESC);
CREATE INDEX idx_observation_response ON observation (questionnaire_response_id);

COMMENT ON TABLE observation IS
  'Scored results, LOINC-coded, UCUM units. This is the resource written back '
  'to the EHR and the feature source for the risk model in 05.';
