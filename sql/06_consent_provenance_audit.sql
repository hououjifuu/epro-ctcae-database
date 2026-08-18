-- =============================================================================
-- 06_consent_provenance_audit.sql
-- Consent, Provenance, AuditEvent, and the de-identified export mapping.
-- These tables exist to satisfy the Privacy Act 1988 (Cth) and the Australian
-- Privacy Principles, and to make model inputs reproducible after the fact.
-- =============================================================================

SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- Consent — separately recorded per purpose. Consent to clinical monitoring is
-- NOT consent to model processing and is NOT consent to registry sharing, so
-- each is its own row and each can be withdrawn independently.
-- -----------------------------------------------------------------------------
CREATE TABLE consent (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id        fhir_id UNIQUE,
  patient_id     UUID NOT NULL REFERENCES patient(id) ON DELETE CASCADE,
  scope_code     fhir_code NOT NULL DEFAULT 'patient-privacy',
  purpose        TEXT NOT NULL CHECK (purpose IN (
                   'clinical-monitoring',   -- collect and show PROMs to the care team
                   'ai-processing',         -- run the risk model on their data
                   'research-secondary',    -- de-identified secondary use
                   'registry-sharing'       -- upload to a cancer registry
                 )),
  status         consent_status NOT NULL DEFAULT 'active',
  granted_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  period_start   DATE NOT NULL DEFAULT CURRENT_DATE,
  period_end     DATE,
  withdrawn_at   TIMESTAMPTZ,
  withdrawal_reason TEXT,
  policy_uri     uri,                    -- the information sheet version shown
  policy_version TEXT NOT NULL,
  captured_by    UUID REFERENCES practitioner(id),
  evidence_ref   TEXT,                   -- signed form / e-signature reference
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (status <> 'inactive' OR withdrawn_at IS NOT NULL)
);

-- At most one active consent per patient per purpose.
CREATE UNIQUE INDEX idx_consent_one_active
  ON consent (patient_id, purpose) WHERE status = 'active';

CREATE INDEX idx_consent_patient ON consent (patient_id, purpose, status);

COMMENT ON TABLE consent IS
  'The AI processing pipeline must check for an active ai-processing consent '
  'before writing any row to risk_assessment. Withdrawal takes effect on the '
  'next scheduled evaluation; existing assessments are retained for audit but '
  'are excluded from the clinician view.';

-- -----------------------------------------------------------------------------
-- Provenance — where a record came from. Applied to any resource whose origin
-- matters: was this observation typed by the patient, derived by the scoring
-- engine, or imported from the EHR?
-- -----------------------------------------------------------------------------
CREATE TABLE provenance (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id         fhir_id UNIQUE,
  target_table    TEXT NOT NULL,          -- 'observation', 'risk_assessment', ...
  target_id       UUID NOT NULL,
  recorded_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  activity_code   fhir_code NOT NULL,     -- 'CREATE', 'DERIVE', 'TRANSFORM'
  agent_type      TEXT NOT NULL CHECK (agent_type IN
                    ('patient', 'practitioner', 'device', 'software', 'ehr-import')),
  agent_patient_id      UUID REFERENCES patient(id),
  agent_practitioner_id UUID REFERENCES practitioner(id),
  agent_software        TEXT,             -- 'scoring-engine v2.1', 'model deterioration-risk v1.3'
  source_system         TEXT,             -- 'Epic', 'HAPI FHIR R4', 'PWA'
  entity_role           TEXT              -- 'source', 'derivation'
);

CREATE INDEX idx_provenance_target ON provenance (target_table, target_id);

-- -----------------------------------------------------------------------------
-- AuditEvent — every access to patient data. Append-only.
-- -----------------------------------------------------------------------------
CREATE TABLE audit_event (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fhir_id           fhir_id UNIQUE,
  occurred_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  action            audit_action NOT NULL,
  outcome_code      SMALLINT NOT NULL DEFAULT 0,  -- 0 success, 4 minor, 8 serious, 12 major
  type_code         fhir_code NOT NULL,           -- 'rest', 'export', 'login'
  subtype_code      fhir_code,
  -- Who
  actor_practitioner_id UUID REFERENCES practitioner(id),
  actor_patient_id      UUID REFERENCES patient(id),
  actor_software        TEXT,
  actor_ip              INET,
  session_id            TEXT,
  smart_scopes          TEXT,             -- OAuth2 scopes presented on the request
  -- What
  entity_table      TEXT NOT NULL,
  entity_id         UUID,
  patient_id        UUID REFERENCES patient(id),  -- always populated if patient-scoped
  query_string      TEXT,
  description       TEXT
);

CREATE INDEX idx_audit_patient_time ON audit_event (patient_id, occurred_at DESC);
CREATE INDEX idx_audit_actor_time ON audit_event (actor_practitioner_id, occurred_at DESC);
CREATE INDEX idx_audit_entity ON audit_event (entity_table, entity_id);

-- Append-only enforcement: no updates or deletes on the audit trail.
CREATE RULE audit_event_no_update AS ON UPDATE TO audit_event DO INSTEAD NOTHING;
CREATE RULE audit_event_no_delete AS ON DELETE TO audit_event DO INSTEAD NOTHING;

-- -----------------------------------------------------------------------------
-- De-identification mapping — the only place a pseudonym links back to a real
-- patient. Held separately so it can be stored under different access control,
-- or destroyed to make an export permanently non-reversible.
-- -----------------------------------------------------------------------------
CREATE TABLE deident_map (
  pseudonym_id  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  patient_id    UUID NOT NULL UNIQUE REFERENCES patient(id) ON DELETE CASCADE,
  cohort_key    TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE deident_map IS
  'Held in a separate tablespace with its own grants. Dropping this table '
  'renders every prior research export irreversibly de-identified.';
