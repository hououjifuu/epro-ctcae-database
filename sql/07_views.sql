-- =============================================================================
-- 07_views.sql
-- Read models backing the two screens in the prototype: the care-team dashboard
-- and the patient detail page.
-- =============================================================================

SET search_path TO epro_ctcae, public;

-- -----------------------------------------------------------------------------
-- v_patient_current_status
-- One row per active patient. Backs the "Patient overview" table.
-- -----------------------------------------------------------------------------
CREATE VIEW v_patient_current_status AS
SELECT
  p.id                          AS patient_id,
  p.family_name,
  p.given_name,
  cp.id                         AS care_plan_id,
  fp.name                       AS protocol_name,
  cp.period_start               AS pathway_start_date,
  (CURRENT_DATE - cp.period_start) AS pathway_day,
  last_r.authored_at            AS last_check_in_at,
  next_t.scheduled_date         AS next_check_in_date,
  open_a.max_severity           AS current_severity,
  COALESCE(open_a.open_count, 0) AS open_alert_count,
  latest_risk.risk_probability  AS latest_risk_probability,
  latest_risk.trajectory_deviation_sd
FROM patient p
JOIN care_plan cp            ON cp.patient_id = p.id AND cp.status = 'active'
JOIN followup_protocol fp    ON fp.id = cp.protocol_id
LEFT JOIN LATERAL (
  SELECT qr.authored_at
  FROM questionnaire_response qr
  WHERE qr.patient_id = p.id AND qr.status = 'completed'
  ORDER BY qr.authored_at DESC LIMIT 1
) last_r ON TRUE
LEFT JOIN LATERAL (
  SELECT t.scheduled_date
  FROM task t
  WHERE t.patient_id = p.id AND t.status IN ('requested', 'ready', 'in-progress')
  ORDER BY t.scheduled_date ASC LIMIT 1
) next_t ON TRUE
LEFT JOIN LATERAL (
  -- max() is not defined for enum types, so the highest severity is taken by
  -- ordering on the enum instead of aggregating it.
  SELECT
    (SELECT a2.severity
       FROM alert a2
      WHERE a2.patient_id = p.id AND a2.status IN ('new', 'acknowledged')
      ORDER BY a2.severity DESC LIMIT 1) AS max_severity,
    count(*) AS open_count
  FROM alert a
  WHERE a.patient_id = p.id AND a.status IN ('new', 'acknowledged')
) open_a ON TRUE
LEFT JOIN LATERAL (
  SELECT ra.risk_probability, ra.trajectory_deviation_sd
  FROM risk_assessment ra
  WHERE ra.patient_id = p.id
  ORDER BY ra.computed_at DESC LIMIT 1
) latest_risk ON TRUE
WHERE p.is_active;

-- -----------------------------------------------------------------------------
-- v_symptom_trajectory
-- One row per symptom per time point. Backs the trajectory chart.
-- -----------------------------------------------------------------------------
CREATE VIEW v_symptom_trajectory AS
SELECT
  o.patient_id,
  o.pathway_day,
  o.effective_at,
  cs.name          AS code_system,
  c.code           AS symptom_code,
  c.display        AS symptom_label,
  o.value_quantity AS severity_value,
  o.value_unit_ucum,
  o.interpretation_code,
  o.questionnaire_response_id
FROM observation o
JOIN concept c      ON c.id = o.code_concept_id
JOIN code_system cs ON cs.id = c.code_system_id
WHERE o.status = 'final'
  AND o.category_code = 'survey';

-- -----------------------------------------------------------------------------
-- v_alert_explanation
-- Flattens an alert together with every piece of evidence behind it, labelled
-- by source. Backs the "Why this patient is flagged" panel.
-- -----------------------------------------------------------------------------
CREATE VIEW v_alert_explanation AS
SELECT
  a.id             AS alert_id,
  a.patient_id,
  a.severity,
  a.status,
  a.summary_text,
  a.suggested_action,
  a.raised_at,
  ae.source,
  ae.explanation_text,
  -- rule side
  rd.rule_key,
  rd.title         AS rule_title,
  rd.clinical_source,
  re.observed_value,
  -- model side
  am.model_key,
  am.version       AS model_version,
  ra.risk_probability,
  ra.trajectory_deviation_sd,
  am.alert_threshold
FROM alert a
JOIN alert_evidence ae      ON ae.alert_id = a.id
LEFT JOIN rule_evaluation re ON re.id = ae.rule_evaluation_id
LEFT JOIN rule_definition rd ON rd.id = re.rule_definition_id
LEFT JOIN risk_assessment ra ON ra.id = ae.risk_assessment_id
LEFT JOIN ai_model am        ON am.id = ra.ai_model_id;

-- -----------------------------------------------------------------------------
-- v_response_rate
-- Completion of scheduled check-ins, by protocol and milestone. This is the
-- primary feasibility metric for the viability section.
-- -----------------------------------------------------------------------------
CREATE VIEW v_response_rate AS
SELECT
  fp.name                              AS protocol_name,
  t.milestone,
  count(*)                             AS tasks_scheduled,
  count(*) FILTER (WHERE t.status = 'completed') AS tasks_completed,
  round(
    100.0 * count(*) FILTER (WHERE t.status = 'completed') / NULLIF(count(*), 0),
    1
  )                                    AS completion_pct,
  round(avg(qr.completion_seconds) FILTER (WHERE qr.completion_seconds IS NOT NULL), 0)
                                       AS mean_completion_seconds
FROM task t
JOIN care_plan cp         ON cp.id = t.care_plan_id
JOIN followup_protocol fp ON fp.id = cp.protocol_id
LEFT JOIN questionnaire_response qr ON qr.id = t.response_id
WHERE t.window_end < CURRENT_DATE
GROUP BY fp.name, t.milestone;

-- -----------------------------------------------------------------------------
-- v_alert_performance
-- Alert volume and clinician engagement, split by source. Used to compare the
-- rule layer against the model layer and to monitor alert fatigue.
-- -----------------------------------------------------------------------------
CREATE VIEW v_alert_performance AS
SELECT
  ae.source,
  a.severity,
  date_trunc('month', a.raised_at)::date AS month,
  count(DISTINCT a.id)                   AS alerts_raised,
  count(DISTINCT a.id) FILTER (WHERE a.status IN ('acknowledged', 'actioned'))
                                         AS alerts_engaged,
  count(DISTINCT a.id) FILTER (WHERE a.status = 'dismissed') AS alerts_dismissed,
  round(avg(EXTRACT(EPOCH FROM (a.acknowledged_at - a.raised_at)) / 60.0), 1)
                                         AS mean_minutes_to_acknowledge
FROM alert a
JOIN alert_evidence ae ON ae.alert_id = a.id
GROUP BY ae.source, a.severity, date_trunc('month', a.raised_at);

-- -----------------------------------------------------------------------------
-- v_research_export
-- De-identified extract. Joins through deident_map and never exposes a name,
-- an identifier, or a date of birth. Dates are expressed as pathway-day
-- offsets rather than calendar dates.
-- -----------------------------------------------------------------------------
CREATE VIEW v_research_export AS
SELECT
  dm.pseudonym_id,
  dm.cohort_key,
  p.gender,
  CASE
    WHEN cp.period_start IS NOT NULL
      THEN date_part('year', age(cp.period_start, p.birth_date))::int
    ELSE NULL
  END AS age_at_pathway_start,
  cond.code_concept_id  AS diagnosis_concept_id,
  proc.code_concept_id  AS procedure_concept_id,
  o.pathway_day,
  o.code_concept_id     AS observation_concept_id,
  o.value_quantity,
  ra.risk_probability,
  ra.trajectory_deviation_sd
FROM deident_map dm
JOIN patient p                    ON p.id = dm.patient_id
JOIN questionnaire_response qr    ON qr.patient_id = p.id
LEFT JOIN task t                   ON t.id = qr.task_id
LEFT JOIN care_plan cp             ON cp.id = t.care_plan_id
LEFT JOIN clinical_procedure proc  ON proc.id = cp.procedure_id
LEFT JOIN condition cond           ON cond.id = cp.condition_id
LEFT JOIN observation o            ON o.questionnaire_response_id = qr.id
LEFT JOIN risk_assessment ra       ON ra.questionnaire_response_id = qr.id
WHERE EXISTS (
  SELECT 1 FROM consent cn
  WHERE cn.patient_id = p.id
    AND cn.purpose = 'research-secondary'
    AND cn.status = 'active'
);

COMMENT ON VIEW v_research_export IS
  'Age is derived to a whole year and no calendar dates are exposed. The view '
  'is filtered by active research-secondary consent, so withdrawal removes a '
  'patient from all future extracts automatically.';
