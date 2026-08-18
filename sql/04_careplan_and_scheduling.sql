-- =============================================================================
-- 04_careplan_and_scheduling.sql
-- CarePlan, follow-up protocol, Task (scheduled check-ins), reminders.
-- =============================================================================

SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- Follow-up protocol — the reusable template. A protocol says WHICH instrument
-- is administered at WHICH milestone, expressed as an offset in days from the
-- CarePlan start date. Instantiating a protocol for one patient produces Tasks.
-- -----------------------------------------------------------------------------
CREATE TABLE followup_protocol (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name          TEXT NOT NULL,            -- 'Colorectal cancer symptom monitoring 12-month'
  version       TEXT NOT NULL,
  cancer_type_concept_id BIGINT REFERENCES concept(id),
  description   TEXT,
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (name, version)
);

CREATE TABLE followup_protocol_step (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  protocol_id       UUID NOT NULL REFERENCES followup_protocol(id) ON DELETE CASCADE,
  milestone         fhir_code NOT NULL,
  offset_days       INTEGER NOT NULL,       -- days after care_plan.period_start
  window_before_days INTEGER NOT NULL DEFAULT 2,
  window_after_days  INTEGER NOT NULL DEFAULT 3,
  questionnaire_id  UUID NOT NULL REFERENCES questionnaire(id),
  is_mandatory      BOOLEAN NOT NULL DEFAULT TRUE,
  UNIQUE (protocol_id, milestone),
  CHECK (offset_days >= 0)
);

-- -----------------------------------------------------------------------------
-- CarePlan — one patient's instantiation of a protocol.
-- -----------------------------------------------------------------------------
CREATE TABLE care_plan (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id         fhir_id UNIQUE,
  patient_id      UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  procedure_id    UUID REFERENCES clinical_procedure(id), -- optional procedural context
  protocol_id     UUID NOT NULL REFERENCES followup_protocol(id),
  condition_id    UUID REFERENCES condition(id),
  status          care_plan_status NOT NULL DEFAULT 'active',
  intent          TEXT NOT NULL DEFAULT 'plan',
  period_start    DATE NOT NULL,          -- generic Day 0 for this monitoring pathway
  period_end      DATE,
  author_id       UUID REFERENCES practitioner(id),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (period_end IS NULL OR period_end >= period_start)
);

-- The prototype keeps at most one active monitoring CarePlan per patient.
-- Historical completed plans remain available for longitudinal audit and research.
CREATE UNIQUE INDEX idx_care_plan_one_active
  ON care_plan (patient_id) WHERE status = 'active';

-- -----------------------------------------------------------------------------
-- Task — one scheduled check-in. This is the row the reminder engine reads and
-- the row the patient's "you have a questionnaire due" notification points at.
-- -----------------------------------------------------------------------------
CREATE TABLE task (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id            fhir_id UNIQUE,
  care_plan_id       UUID NOT NULL REFERENCES care_plan(id) ON DELETE CASCADE,
  patient_id         UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  questionnaire_id   UUID NOT NULL REFERENCES questionnaire(id),
  protocol_step_id   UUID REFERENCES followup_protocol_step(id),
  milestone          fhir_code NOT NULL,
  status             task_status NOT NULL DEFAULT 'requested',
  scheduled_date     DATE NOT NULL,
  window_start       DATE NOT NULL,
  window_end         DATE NOT NULL,
  completed_at       TIMESTAMPTZ,
  response_id        UUID REFERENCES questionnaire_response(id),
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (window_end >= window_start),
  CHECK (status <> 'completed' OR response_id IS NOT NULL)
);

CREATE INDEX idx_task_due ON task (scheduled_date)
  WHERE status IN ('requested', 'ready', 'in-progress');
CREATE INDEX idx_task_patient ON task (patient_id, scheduled_date);

-- Close the loop: a response points back at the task that requested it.
ALTER TABLE questionnaire_response
  ADD CONSTRAINT fk_qr_task FOREIGN KEY (task_id) REFERENCES task(id);

-- -----------------------------------------------------------------------------
-- Reminders — every nudge sent to the patient, for response-rate analysis.
-- -----------------------------------------------------------------------------
CREATE TABLE reminder (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  task_id       UUID NOT NULL REFERENCES task(id) ON DELETE CASCADE,
  patient_id    UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  channel       TEXT NOT NULL CHECK (channel IN ('push', 'sms', 'email', 'phone')),
  sent_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  delivered_at  TIMESTAMPTZ,
  opened_at     TIMESTAMPTZ,
  attempt_no    SMALLINT NOT NULL DEFAULT 1,
  template_key  TEXT
);

CREATE INDEX idx_reminder_task ON reminder (task_id, sent_at DESC);
