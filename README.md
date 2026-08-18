# ePRO-CTCAE Platform — Database Schema

PostgreSQL 16 schema for a standards-based cancer symptom monitoring platform covering **treatment and follow-up**. The schema is no longer tied to a post-operative pathway: a monitoring `CarePlan` defines its own pathway start date, while procedures and systemic treatments are retained as optional clinical context.

The persistence model mirrors FHIR R4 resources so that the database and API use the same clinical information model rather than maintaining a separate proprietary representation.

## Architecture at a glance

The repository is organised as an ordered PostgreSQL migration set:

1. extensions, schema and enums;
2. core clinical resources;
3. questionnaires, responses and observations;
4. care plans and scheduling;
5. rules, AI outputs and alerts;
6. consent, provenance and audit;
7. read-model views;
8. reference seed data; and
9. read-only installation verification.

The PostgreSQL database name and schema namespace are both **`epro_ctcae`**. The product display name is **ePRO-CTCAE**.

## Running it

Prerequisite: PostgreSQL 16 with `psql` available on your command line. From the repository root:

```bash
createdb epro_ctcae
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/01_extensions_and_enums.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/02_core_clinical.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/03_questionnaire_and_observation.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/04_careplan_and_scheduling.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/05_rules_ai_and_alerts.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/06_consent_provenance_audit.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/07_views.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/08_seed_reference_data.sql
psql -d epro_ctcae -v ON_ERROR_STOP=1 -f sql/09_verify_installation.sql
```

If PostgreSQL requires an explicit user or host, add options such as `-U postgres -h localhost` to each command. The scripts use `ON_ERROR_STOP` so installation stops at the first SQL error.

The generalised schema contains **34 tables, 6 views and 17 enumerated types**. Files `01` through `08` build and seed the database; `09_verify_installation.sql` performs a read-only smoke test.

## Scope of the generalised model

The platform supports longitudinal PRO-CTCAE symptom monitoring during cancer treatment and follow-up. The monitoring schedule is anchored to `care_plan.period_start`, which acts as pathway Day 0. This means the same schema can support a post-operative pathway, chemotherapy monitoring, radiotherapy monitoring, treatment-completion follow-up, or another cancer-specific monitoring protocol without requiring surgery to exist.

A `clinical_procedure` can still be linked to a CarePlan when surgery is relevant, but `procedure_id` is optional. Systemic treatment context can be represented through `medication_administration`. The seeded example remains a colorectal cancer monitoring pathway, but it is no longer structurally post-operative.

## Resource mapping

| FHIR resource | Table(s) | Terminology / role |
|---|---|---|
| Patient | `patient` | AU identifiers such as IHI and MRN |
| Practitioner / Organization | `practitioner`, `organization`, `care_team_member` | HPI-I, HPI-O |
| Encounter | `encounter` | Oncology care context |
| Condition | `condition` | SNOMED CT-AU |
| Procedure | `clinical_procedure` | Optional procedural treatment context |
| MedicationAdministration | `medication_administration` | Optional systemic treatment exposure |
| Questionnaire (+ SDC) | `questionnaire`, `questionnaire_item`, `answer_option_set`, `answer_option` | PRO-CTCAE item definitions and computable questionnaire logic |
| QuestionnaireResponse | `questionnaire_response`, `questionnaire_response_item` | Original patient-reported responses |
| Observation | `observation` | Structured symptom results; LOINC / SNOMED CT-AU / UCUM where appropriate |
| CarePlan | `care_plan`, `followup_protocol`, `followup_protocol_step` | Monitoring pathway and schedule |
| Task | `task`, `reminder` | Scheduled reporting and clinical workflow |
| RiskAssessment | `risk_assessment`, `risk_contribution`, `ai_model` | Optional AI deterioration-risk output |
| Communication / CDS | `alert`, `alert_evidence`, `cds_card_delivery` | Rule/model signals and clinician-facing delivery |
| Consent | `consent` | Purpose-specific consent |
| Provenance | `provenance` | Data origin and derivation |
| AuditEvent | `audit_event` | Append-only audit record |
| Platform-specific | `rule_definition`, `rule_evaluation`, `code_system`, `concept`, `deident_map` | CQL rules, terminology and de-identification |

`procedure` is a reserved SQL word, so the FHIR Procedure persistence table is named `clinical_procedure`.

## Entity relationships

```mermaid
erDiagram
    patient ||--o{ encounter : has
    patient ||--o{ condition : diagnosed
    patient ||--o{ clinical_procedure : undergoes
    patient ||--o{ medication_administration : receives
    patient ||--o{ care_team_member : "cared for by"
    patient ||--o{ consent : grants
    practitioner ||--o{ care_team_member : "member of"

    clinical_procedure o|--o{ care_plan : "optional context"
    followup_protocol ||--o{ followup_protocol_step : contains
    followup_protocol ||--o{ care_plan : "instantiated as"
    patient ||--o{ care_plan : follows
    care_plan ||--o{ task : schedules
    task ||--o{ reminder : nudges

    questionnaire ||--o{ questionnaire_item : contains
    answer_option_set ||--o{ answer_option : offers
    questionnaire_item }o--|| answer_option_set : uses
    questionnaire ||--o{ questionnaire_response : "answered as"
    task ||--o| questionnaire_response : fulfilled_by

    questionnaire_response ||--o{ questionnaire_response_item : contains
    questionnaire_response ||--o{ observation : scored_into
    questionnaire_response ||--o{ rule_evaluation : evaluated_by
    questionnaire_response ||--o{ risk_assessment : scored_by

    rule_definition ||--o{ rule_evaluation : applied_as
    ai_model ||--o{ risk_assessment : produces
    risk_assessment ||--o{ risk_contribution : explained_by

    alert ||--o{ alert_evidence : justified_by
    rule_evaluation ||--o| alert_evidence : "source (rule)"
    risk_assessment ||--o| alert_evidence : "source (model)"
    alert ||--o{ cds_card_delivery : delivered_as

    patient ||--o| deident_map : pseudonymised_by
```

## Key design decisions

**Database and schema naming.** The product is written as `ePRO-CTCAE` in the report and user interface. PostgreSQL identifiers use `epro_ctcae` because unquoted database identifiers should avoid hyphens and mixed case.

**The monitoring clock belongs to the CarePlan.** `care_plan.period_start` is the generic pathway origin. `followup_protocol_step.offset_days` is interpreted relative to this date. A surgery date no longer controls the schedule. The prototype allows one active monitoring CarePlan per patient while retaining completed plans historically.

**Pathway timing is general rather than post-operative.** `pathway_day` replaces `post_op_day` in `questionnaire_response`, `observation`, `risk_assessment` and the read-model views. It represents days since `care_plan.period_start`.

**Milestones are extensible.** Milestone values are stored as `fhir_code` rather than a fixed post-operative enum. Different protocols can therefore use labels such as `baseline`, `day7`, `cycle2`, or `month3` without changing the schema.

**Procedures are optional context.** `care_plan.procedure_id` is nullable. A procedure can explain the treatment context when relevant, but a monitoring pathway can exist without surgery.

**Systemic treatment can be represented.** `medication_administration` stores selected treatment exposure imported from the EHR, allowing symptom trajectories to be interpreted in the context of chemotherapy or other systemic treatment without attempting to replace the EHR medication record.

**Rules and model outputs remain separate.** `rule_evaluation` and `risk_assessment` are distinct tables joined to alerts through `alert_evidence`. A deterministic threshold breach is never collapsed into the same score as a probabilistic AI estimate.

**Rules must cite a source.** `rule_definition.clinical_source` is `NOT NULL`. Thresholds should come from the PRO-CTCAE item library or an approved clinical protocol rather than being invented by the platform.

**AI remains supplementary and consent-controlled.** A model cannot be activated without recorded validation metrics. The AI pipeline should check for active `ai-processing` consent before creating a `risk_assessment`; patients who decline AI can still use the rule-based monitoring pathway.

**Raw answers are preserved.** `questionnaire_response_item` is not intended to be overwritten. A correction creates an amended response, preserving the original patient-reported record.

**Traceability is explicit.** `provenance` stores origin and derivation information, while `audit_event` is designed as append-only. This supports longitudinal data permanence and auditability.

## Prototype views

- `v_patient_current_status` — active monitoring pathway, pathway day, next check-in, open alerts and latest AI risk.
- `v_symptom_trajectory` — longitudinal symptom observations by `pathway_day`.
- `v_alert_explanation` — separates rule evidence from model evidence.
- `v_response_rate` — completion of scheduled patient reports.
- `v_alert_performance` — clinician engagement and alert-fatigue measures.
- `v_research_export` — consent-filtered de-identified export using pathway-relative timing rather than calendar dates.

## Seed data

`08_seed_reference_data.sql` contains illustrative placeholder data for a **colorectal cancer symptom monitoring 12-month** pathway. The seeded safety rules use fever, pain and nausea rather than surgery-specific wound rules. The model registry entry describes general clinically significant symptom deterioration rather than post-operative recovery.

The seed codes are placeholders only and must be replaced with verified values from current SNOMED CT-AU, LOINC and NCI PRO-CTCAE releases before real use.

## Data permanence

PostgreSQL 16 is used as the persistent data store. Longitudinal records are retained rather than replaced: QuestionnaireResponses and Observations are time-stamped, amended responses preserve earlier patient answers, Provenance captures derivation, and append-only AuditEvent records preserve access and change history. This allows symptom trajectories and subsequent corrections to remain traceable over time.

## Before real deployment

- Replace every placeholder terminology code with verified values from the relevant current release.
- Confirm permission and licensing requirements for the NCI PRO-CTCAE item library.
- Add row-level security policies for patient-linked clinical tables.
- Configure TLS in transit, encryption at rest, secure secret management and Australian data residency as deployment controls.
- Validate all monitoring schedules and rule thresholds with the relevant oncology service before activation.
- Validate the AI model prospectively and complete clinical, fairness and regulatory review before setting `ai_model.is_active = TRUE`.

For the authoritative field-level definition, use the SQL files in [`sql/`](sql/). [`docs/table_structures.md`](docs/table_structures.md) provides a compact reference to the main tables.
