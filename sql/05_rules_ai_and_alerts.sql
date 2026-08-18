-- =============================================================================
-- 05_rules_ai_and_alerts.sql
-- The decision layer: deterministic rules, the model registry, risk assessments
-- with per-feature attribution, and the alerts delivered through CDS Hooks.
--
-- Design rule enforced structurally in this file:
--   a rule firing and a model score are stored in SEPARATE tables and joined to
--   an alert through signal_source. They are never merged into one "score", so
--   a clinician (and an auditor) can always tell which layer produced a signal.
-- =============================================================================

SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- Rule definition — the safety net. Expressed in CQL so the logic is shareable
-- and reviewable rather than embedded in application code.
-- -----------------------------------------------------------------------------
CREATE TABLE rule_definition (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_key          TEXT NOT NULL,           -- 'FEVER_SEVERE', 'PAIN_UNCONTROLLED'
  version           TEXT NOT NULL,
  title             TEXT NOT NULL,
  description       TEXT NOT NULL,           -- plain English, shown in the alert
  cql_expression    TEXT NOT NULL,           -- the executable logic
  trigger_item_code_id BIGINT REFERENCES concept(id),  -- PRO-CTCAE item it watches
  threshold_ordinal SMALLINT,                -- fires at or above this severity
  severity          alert_severity NOT NULL,
  clinical_source   TEXT NOT NULL,           -- 'PRO-CTCAE item library', 'local protocol'
  source_reference  TEXT,                    -- citation or protocol document ID
  is_active         BOOLEAN NOT NULL DEFAULT TRUE,
  effective_from    DATE NOT NULL DEFAULT CURRENT_DATE,
  effective_to      DATE,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (rule_key, version)
);

COMMENT ON COLUMN rule_definition.clinical_source IS
  'Where the threshold comes from. Every rule must cite a published standard or '
  'an approved local protocol — the platform does not invent clinical thresholds.';

CREATE UNIQUE INDEX idx_rule_one_active ON rule_definition (rule_key)
  WHERE is_active AND effective_to IS NULL;

-- -----------------------------------------------------------------------------
-- Rule evaluation — one row per rule per response, whether or not it fired.
-- Storing non-firings as well makes it possible to audit "why was this NOT
-- flagged", which matters more than the positive case in a safety review.
-- -----------------------------------------------------------------------------
CREATE TABLE rule_evaluation (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_definition_id        UUID NOT NULL REFERENCES rule_definition(id),
  questionnaire_response_id UUID NOT NULL
                              REFERENCES questionnaire_response(id) ON DELETE CASCADE,
  patient_id                UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  fired                     BOOLEAN NOT NULL,
  observed_value            TEXT,            -- the value that triggered it
  evaluated_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
  engine_version            TEXT NOT NULL,
  UNIQUE (rule_definition_id, questionnaire_response_id)
);

CREATE INDEX idx_rule_eval_fired ON rule_evaluation (patient_id, evaluated_at DESC)
  WHERE fired;

-- -----------------------------------------------------------------------------
-- Model registry — every deployed model version, with the validation evidence
-- required to justify its use. A model without recorded performance metrics
-- cannot be marked active.
-- -----------------------------------------------------------------------------
CREATE TABLE ai_model (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  model_key            TEXT NOT NULL,        -- 'deterioration-risk'
  version              TEXT NOT NULL,
  algorithm            TEXT NOT NULL,        -- 'gradient boosting', 'logistic regression'
  purpose              TEXT NOT NULL,        -- what it predicts, in plain English
  prediction_horizon_days INTEGER NOT NULL,
  -- Training provenance
  training_data_note   TEXT NOT NULL,
  training_n           INTEGER,
  training_period_start DATE,
  training_period_end   DATE,
  -- Validation evidence
  validation_auroc     NUMERIC(4,3),
  validation_sensitivity NUMERIC(4,3),
  validation_specificity NUMERIC(4,3),
  validation_ppv       NUMERIC(4,3),
  calibration_note     TEXT,
  fairness_audit_note  TEXT,                 -- subgroup performance, required
  -- Operating point
  alert_threshold      NUMERIC(4,3) NOT NULL,
  -- Governance
  regulatory_class     TEXT,                 -- TGA SaMD classification if applicable
  approved_by          TEXT,
  approved_at          DATE,
  is_active            BOOLEAN NOT NULL DEFAULT FALSE,
  deployed_at          TIMESTAMPTZ,
  retired_at           TIMESTAMPTZ,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (model_key, version),
  CHECK (alert_threshold BETWEEN 0 AND 1),
  -- A model cannot go live without validation evidence recorded.
  CHECK (NOT is_active OR (validation_auroc IS NOT NULL
                       AND validation_sensitivity IS NOT NULL
                       AND validation_specificity IS NOT NULL))
);

CREATE UNIQUE INDEX idx_model_one_active ON ai_model (model_key) WHERE is_active;

-- -----------------------------------------------------------------------------
-- Risk assessment — one model output for one response.
-- Maps to FHIR RiskAssessment.
-- -----------------------------------------------------------------------------
CREATE TABLE risk_assessment (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id                   fhir_id UNIQUE,
  patient_id                UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  questionnaire_response_id UUID NOT NULL
                              REFERENCES questionnaire_response(id) ON DELETE CASCADE,
  ai_model_id               UUID NOT NULL REFERENCES ai_model(id),
  risk_probability          NUMERIC(5,4) NOT NULL,
  risk_band                 alert_severity NOT NULL,
  exceeded_threshold        BOOLEAN NOT NULL,
  -- Trajectory comparison: how far the patient sits from the expected symptom
  -- trajectory for their protocol and pathway day.
  trajectory_deviation_sd   NUMERIC(6,3),
  pathway_day               INTEGER,
  feature_vector            JSONB,           -- inputs used, for reproducibility
  computed_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  inference_ms              INTEGER,
  UNIQUE (questionnaire_response_id, ai_model_id),
  CHECK (risk_probability BETWEEN 0 AND 1)
);

CREATE INDEX idx_risk_patient_time ON risk_assessment (patient_id, computed_at DESC);
CREATE INDEX idx_risk_exceeded ON risk_assessment (computed_at DESC)
  WHERE exceeded_threshold;

-- -----------------------------------------------------------------------------
-- Risk contribution — per-feature attribution, so the alert can state WHICH
-- symptoms drove the score. Explainability is a stored artefact, not something
-- recomputed at display time.
-- -----------------------------------------------------------------------------
CREATE TABLE risk_contribution (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  risk_assessment_id  UUID NOT NULL REFERENCES risk_assessment(id) ON DELETE CASCADE,
  rank                SMALLINT NOT NULL,
  feature_key         TEXT NOT NULL,          -- 'pain_severity_slope_7d'
  feature_label       TEXT NOT NULL,          -- 'Pain severity rising'
  concept_id          BIGINT REFERENCES concept(id),
  contribution_value  NUMERIC(8,5) NOT NULL,  -- signed; e.g. SHAP value
  direction           TEXT NOT NULL CHECK (direction IN ('increases', 'decreases')),
  UNIQUE (risk_assessment_id, rank),
  UNIQUE (risk_assessment_id, feature_key)
);

-- -----------------------------------------------------------------------------
-- Alert — what the clinician actually sees, delivered as a CDS Hooks card.
-- signal_source records whether a rule or a model raised it; an alert raised by
-- both carries two evidence rows and is never collapsed into one.
-- -----------------------------------------------------------------------------
CREATE TABLE alert (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  patient_id                UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  questionnaire_response_id UUID REFERENCES questionnaire_response(id),
  severity                  alert_severity NOT NULL,
  status                    alert_status NOT NULL DEFAULT 'new',
  summary_text              TEXT NOT NULL,   -- one line, shown on the card
  detail_text               TEXT,
  suggested_action          TEXT,
  raised_at                 TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at                TIMESTAMPTZ,
  -- Clinician response
  acknowledged_by           UUID REFERENCES practitioner(id),
  acknowledged_at           TIMESTAMPTZ,
  actioned_at               TIMESTAMPTZ,
  outcome_note              TEXT,
  dismiss_reason            TEXT,
  superseded_by_alert_id    UUID REFERENCES alert(id),
  created_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (status <> 'acknowledged' OR acknowledged_by IS NOT NULL),
  CHECK (status <> 'dismissed' OR dismiss_reason IS NOT NULL)
);

CREATE INDEX idx_alert_open ON alert (patient_id, severity DESC, raised_at DESC)
  WHERE status IN ('new', 'acknowledged');

-- Evidence rows: why this alert exists. Exactly one of the two references is set.
CREATE TABLE alert_evidence (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  alert_id           UUID NOT NULL REFERENCES alert(id) ON DELETE CASCADE,
  source             signal_source NOT NULL,
  rule_evaluation_id UUID REFERENCES rule_evaluation(id),
  risk_assessment_id UUID REFERENCES risk_assessment(id),
  explanation_text   TEXT NOT NULL,   -- plain English, shown under the card heading
  CHECK (
    (source = 'rule'  AND rule_evaluation_id IS NOT NULL AND risk_assessment_id IS NULL) OR
    (source = 'model' AND risk_assessment_id IS NOT NULL AND rule_evaluation_id IS NULL)
  )
);

CREATE INDEX idx_alert_evidence_alert ON alert_evidence (alert_id);

-- -----------------------------------------------------------------------------
-- CDS Hooks delivery log — did the card actually reach the clinician, and was
-- it engaged with. Needed for the alert-fatigue metric in the viability section.
-- -----------------------------------------------------------------------------
CREATE TABLE cds_card_delivery (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  alert_id        UUID NOT NULL REFERENCES alert(id) ON DELETE CASCADE,
  practitioner_id UUID REFERENCES practitioner(id),
  hook_name       TEXT NOT NULL DEFAULT 'patient-view',
  delivered_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  displayed_at    TIMESTAMPTZ,
  interacted_at   TIMESTAMPTZ,
  suggestion_taken TEXT
);

CREATE INDEX idx_cds_delivery_alert ON cds_card_delivery (alert_id);
