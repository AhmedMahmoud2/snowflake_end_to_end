# Northfield University – Student Learning Engagement Platform
## Snowflake Workshop Dataset

A complete Snowflake platform built around **University Student Learning Engagement** data,
following the **Medallion Architecture** (Landing → Bronze → Silver → Gold → Semantic Layer).

Designed as a 10-episode workshop series covering Snowflake features from setup to AI.

---

## Architecture Overview

```
Source Systems (SIS, VLE, AMS, TMS)
         │
    ┌────▼────┐
    │ LANDING │  Raw data as received. No transformation.
    └────┬────┘
         │  CTAS + audit metadata
    ┌────▼────┐
    │  BRONZE │  Immutable historical record. Append-only. Audit columns added.
    └────┬────┘
         │  Cleaning, validation, joins (Views)
    ┌────▼────┐
    │  SILVER │  Cleaned, conformed, enriched. Business keys resolved.
    └────┬────┘
         │  Dynamic Tables (auto-refreshed aggregations)
    ┌────▼────┐
    │   GOLD  │  KPIs, at-risk flags, engagement scores, trend analysis.
    └────┬────┘
         │  Business-friendly views + Cortex Analyst
    ┌────▼───────────┐
    │ SEMANTIC LAYER │  NLP-ready views. Cortex Search Services.
    └────────────────┘
```

---

## Tables & Data

| Layer    | Object              | Rows      | Description                          |
|----------|---------------------|-----------|--------------------------------------|
| Landing  | student             | 20        | Student demographics + enrolment      |
| Landing  | tutor               | 5         | Academic and pastoral staff           |
| Landing  | course              | 5         | Degree programme catalogue            |
| Landing  | module              | 12        | Module catalogue                      |
| Landing  | enrollment          | ~40       | Student-module enrolments             |
| Landing  | attendance          | ~400      | Session-level attendance register     |
| Landing  | homework_submission | ~100      | Coursework submissions with feedback  |
| Landing  | exam_result         | ~120      | Exam and assessment results           |
| Landing  | tutoring_session    | ~55       | Personal tutor session records        |
| Landing  | learning_flag       | ~15       | At-risk and performance flags         |

**Intentional data quality issues** (for DQ module training):
- Some attendance records have NULL `reason_for_absence`
- Some `days_late` values may be 0 despite late submission dates
- `feedback` VARIANT field is unvalidated raw JSON

---

## Roles

| Role               | Purpose                                      |
|--------------------|----------------------------------------------|
| `uni_admin`        | Full platform administration                 |
| `uni_data_engineer`| ELT pipelines, schema management             |
| `uni_dev`          | Application development, Cortex features     |
| `uni_analyst`      | Tutor reporting, read-only gold/semantic     |

---

## Warehouses

| Warehouse        | Size   | Purpose                               |
|------------------|--------|---------------------------------------|
| `uni_de_wh`      | Large  | ELT pipelines, dynamic table refresh  |
| `uni_dev_wh`     | XSmall | Development and ad hoc queries        |
| `uni_analyst_wh` | Medium | Tutor dashboards, multi-cluster       |
| `uni_cortex_wh`  | Large  | Cortex Analyst, Search, embeddings    |

---

## Workshop Episode Guide

| Episode | File                                  | Topic                              |
|---------|---------------------------------------|------------------------------------|
| 1       | `01_setup_roles_warehouses_grants.sql`| Setup, RBAC, Warehouses            |
| 2       | Git integration (CI/CD)               | Git Workspaces, Schemachange       |
| 3       | `02_landing_ddl.sql` + `03_`          | Data Loading, Staging, COPY INTO   |
| 4       | `04_bronze_tables.sql`                | Bronze Layer, CTAS, Clustering     |
| 5       | `05_silver_views.sql`                 | Silver Layer, Views, VARIANT       |
| 6       | `06_gold_dynamic_materialised_tables` | Gold Layer, Dynamic Tables         |
| 7       | `07_governance_masking_dq.sql`        | Governance, Masking, DMFs, Tags    |
| 8       | `08_semantic_layer_cortex.sql`        | Semantic Layer, Cortex Analyst     |
| 9       | Apache Iceberg integration            | Iceberg tables, external catalogs  |
| 10      | Cortex AI                             | LLM functions, Cortex Complete     |

---

## Quick Start

1. Login to Snowflake with `ACCOUNTADMIN` role
2. Open a new worksheet
3. Run scripts in order: `01` → `02` → `03` → `04` → `05` → `06` → `07` → `08`
4. Switch to `UNI_ANALYST` role and run verification queries in `09_run_all.sql`

---

## Key Snowflake Features Demonstrated

- Role-Based Access Control (RBAC) with role hierarchies
- Multi-cluster warehouses with auto-suspend/resume
- Semi-structured data (VARIANT) for JSON feedback and action points
- **Dynamic Tables** (auto-refreshed materialised aggregations)
- **Data Masking Policies** for student PII (GDPR alignment)
- **Data Metric Functions** for automated data quality monitoring
- **Object Tags** for data classification
- **Cortex Search Services** for semantic search over tutoring notes
- **Cortex Analyst** integration via semantic layer views
- Clustering keys for query performance optimisation

---

*Northfield University is a fictional institution created for workshop purposes.*
*All student data is synthetic and randomly generated.*
