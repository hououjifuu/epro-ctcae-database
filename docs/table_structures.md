# Cancer ePRO-CTCAE Schema — Compact Table Reference

This file summarises the generalised schema. The SQL DDL in `sql/` is authoritative.

## Terminology and identity

| Table | Main purpose |
|---|---|
| `code_system` | Canonical code-system metadata |
| `concept` | Coded concepts used by the platform |
| `organization` | Healthcare organisations |
| `practitioner` | Clinicians mirrored from the EHR |
| `patient` | Patient identity and demographics |
| `care_team_member` | Patient-to-clinician responsibility |

## Core clinical context

| Table | Key fields / notes |
|---|---|
| `encounter` | Patient, status, class, period, organisation |
| `condition` | Cancer diagnosis, stage and clinical status |
| `clinical_procedure` | Optional procedural context; `performed_start` no longer anchors the monitoring schedule |
| `medication_administration` | Optional systemic treatment context; medication concept, status, effective period, route and dose |

## Questionnaire and longitudinal symptom data

| Table | Key fields / notes |
|---|---|
| `questionnaire` | Versioned PRO-CTCAE instrument definition |
| `questionnaire_item` | Items plus SDC/FHIRPath behaviour |
| `answer_option_set` | Reusable response scales |
| `answer_option` | Coded/ordinal answer values |
| `questionnaire_response` | One patient submission; includes `pathway_day` |
| `questionnaire_response_item` | Immutable raw patient answers |
| `observation` | Derived structured symptom result; includes `pathway_day` |

## Monitoring pathway and scheduling

| Table | Key fields / notes |
|---|---|
| `followup_protocol` | Reusable monitoring protocol |
| `followup_protocol_step` | Milestone (`fhir_code`) and day offset relative to `care_plan.period_start` |
| `care_plan` | Patient-specific monitoring pathway; `period_start` is generic Day 0; `procedure_id` is optional; one active plan per patient in the prototype |
| `task` | Scheduled check-in or workflow task |
| `reminder` | Patient reminders and delivery metrics |

## Decision support

| Table | Key fields / notes |
|---|---|
| `rule_definition` | Versioned CQL safety rule and clinical source |
| `rule_evaluation` | Rule result for each response, including non-firings |
| `ai_model` | Model registry, validation evidence and governance metadata |
| `risk_assessment` | Optional AI risk output; includes `pathway_day` |
| `risk_contribution` | Stored feature-level explanation |
| `alert` | Clinician-facing concern requiring attention |
| `alert_evidence` | Identifies whether evidence came from a rule or model |
| `cds_card_delivery` | CDS Hooks delivery and engagement |

## Governance

| Table | Main purpose |
|---|---|
| `consent` | Purpose-specific patient consent |
| `provenance` | Origin and derivation of data |
| `audit_event` | Append-only audit trail |
| `deident_map` | Controlled pseudonym-to-patient mapping for research export |

## Generalisation changes reflected in the DDL

- `care_plan.period_start` is the monitoring pathway anchor.
- `care_plan.procedure_id` is nullable.
- `post_op_day` has been replaced by `pathway_day`.
- Fixed post-operative milestone enums have been replaced with flexible `fhir_code` milestone labels.
- `medication_administration` represents systemic treatment context.
- Views and research exports use pathway-relative timing.
- Seed protocol, rules and AI descriptions no longer assume surgery or post-operative recovery.
