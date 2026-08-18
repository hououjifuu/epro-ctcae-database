-- =============================================================================
-- 08_seed_reference_data.sql
-- Minimal reference data so the schema can be demonstrated end to end.
-- Clinical codes below are illustrative placeholders for a student prototype.
-- Every code must be replaced with a verified value from the relevant release
-- (SNOMED CT-AU, LOINC, the NCI PRO-CTCAE item library) before any real use.
-- =============================================================================

SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- Code systems
-- -----------------------------------------------------------------------------
INSERT INTO code_system (url, name, version) VALUES
  ('http://snomed.info/sct',              'SNOMED CT-AU',      'AU release'),
  ('http://loinc.org',                    'LOINC',             '2.77'),
  ('http://unitsofmeasure.org',           'UCUM',              '2.1'),
  ('http://terminology.hl7.org/CodeSystem/pro-ctcae', 'PRO-CTCAE', '1.0');

-- -----------------------------------------------------------------------------
-- PRO-CTCAE response scales. The three scales below are reused across items.
-- -----------------------------------------------------------------------------
INSERT INTO answer_option_set (name, description) VALUES
  ('PRO-CTCAE frequency',    'How often the symptom occurred'),
  ('PRO-CTCAE severity',     'How intense the symptom was at its worst'),
  ('PRO-CTCAE interference', 'How much the symptom interfered with usual activities'),
  ('Yes/No',                 'Binary presence');

INSERT INTO answer_option (answer_option_set_id, sequence_no, display_text, ordinal_value)
SELECT s.id, v.seq, v.label, v.ord
FROM answer_option_set s
JOIN (VALUES
  (1, 'Never',            0), (2, 'Rarely',        1), (3, 'Occasionally', 2),
  (4, 'Frequently',       3), (5, 'Almost constantly', 4)
) AS v(seq, label, ord) ON TRUE
WHERE s.name = 'PRO-CTCAE frequency';

INSERT INTO answer_option (answer_option_set_id, sequence_no, display_text, ordinal_value)
SELECT s.id, v.seq, v.label, v.ord
FROM answer_option_set s
JOIN (VALUES
  (1, 'None', 0), (2, 'Mild', 1), (3, 'Moderate', 2),
  (4, 'Severe', 3), (5, 'Very severe', 4)
) AS v(seq, label, ord) ON TRUE
WHERE s.name = 'PRO-CTCAE severity';

INSERT INTO answer_option (answer_option_set_id, sequence_no, display_text, ordinal_value)
SELECT s.id, v.seq, v.label, v.ord
FROM answer_option_set s
JOIN (VALUES
  (1, 'Not at all', 0), (2, 'A little bit', 1), (3, 'Somewhat', 2),
  (4, 'Quite a bit', 3), (5, 'Very much', 4)
) AS v(seq, label, ord) ON TRUE
WHERE s.name = 'PRO-CTCAE interference';

INSERT INTO answer_option (answer_option_set_id, sequence_no, display_text, ordinal_value)
SELECT s.id, v.seq, v.label, v.ord
FROM answer_option_set s
JOIN (VALUES (1, 'No', 0), (2, 'Yes', 1)) AS v(seq, label, ord) ON TRUE
WHERE s.name = 'Yes/No';

-- -----------------------------------------------------------------------------
-- Concepts used by the seeded rules and observations.
-- Codes are placeholders — verify before use.
-- -----------------------------------------------------------------------------
INSERT INTO concept (code_system_id, code, display)
SELECT cs.id, v.code, v.display
FROM code_system cs
JOIN (VALUES
  ('PLACEHOLDER-FEVER',      'Fever'),
  ('PLACEHOLDER-PAIN',       'Pain'),
  ('PLACEHOLDER-FATIGUE',    'Fatigue'),
  ('PLACEHOLDER-NAUSEA',     'Nausea'),
  ('PLACEHOLDER-APPETITE',   'Decreased appetite')
) AS v(code, display) ON TRUE
WHERE cs.name = 'PRO-CTCAE';

-- -----------------------------------------------------------------------------
-- Follow-up protocol: baseline, D7, D14, W6, M3, M6, M12.
-- -----------------------------------------------------------------------------
INSERT INTO followup_protocol (name, version, description)
VALUES ('Colorectal cancer symptom monitoring 12-month', '1.0',
        'Longitudinal PRO-CTCAE symptom monitoring during treatment and follow-up for colorectal cancer.');

-- Steps reference a questionnaire; insert the questionnaire first in a real load.
-- The offsets below are the schedule the platform implements.
--   baseline 0 | day7 7 | day14 14 | week6 42 | month3 90 | month6 180 | month12 365

-- -----------------------------------------------------------------------------
-- Rule definitions — the safety net. Each cites its clinical source.
-- -----------------------------------------------------------------------------
INSERT INTO rule_definition
  (rule_key, version, title, description, cql_expression,
   threshold_ordinal, severity, clinical_source)
VALUES
  ('FEVER_SEVERE', '1.0',
   'Fever at severe grade',
   'Fever reported at severity grade 3 or above.',
   'exists([Observation: code in "Fever"] O where O.value >= 3)',
   3, 'critical', 'PRO-CTCAE item library'),

  ('PAIN_UNCONTROLLED', '1.0',
   'Uncontrolled pain',
   'Pain severity grade 3 or above with interference grade 3 or above.',
   'exists([Observation: code in "Pain"] O where O.value >= 3)',
   3, 'high', 'PRO-CTCAE item library'),

  ('NAUSEA_SEVERE', '1.0',
   'Severe nausea',
   'Nausea reported at severity grade 3 or above.',
   'exists([Observation: code in "Nausea"] O where O.value >= 3)',
   3, 'high', 'PRO-CTCAE item library');

-- -----------------------------------------------------------------------------
-- Model registry entry. Inactive until validation metrics are recorded — the
-- CHECK constraint on ai_model enforces this.
-- -----------------------------------------------------------------------------
INSERT INTO ai_model
  (model_key, version, algorithm, purpose, prediction_horizon_days,
   training_data_note, alert_threshold, is_active)
VALUES
  ('deterioration-risk', '0.1-dev', 'gradient boosting',
   'Estimates the probability of clinically significant symptom deterioration '
   'requiring additional clinical review within the prediction horizon, and '
   'compares the patient''s trajectory with the expected protocol trajectory.',
   14,
   'Retrospective longitudinal PRO-CTCAE trajectories linked to unplanned '
   'clinical review or acute-care use. Cohort, period, and size must be recorded '
   'before activation.',
   0.60, FALSE);
