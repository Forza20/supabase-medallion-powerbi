# Examples

One finished, scored build to look at when a phase leaves you unsure how to write something.

**Read only the one file the table below names for your phase or decision ID. Never read the whole
folder.** Never copy numbers, thresholds, status names or schema names: measure your own data and
log your own decisions.

## saas-invoices

SaaS invoices: 20,000 invoice lines, 8 CSV files, 10 injected data-quality problems (mixed formats,
many-to-many fanout, wide month columns, non-revenue statuses, amount anomalies, missing and future
dates, incomplete last month, versioned prices, CRM/Billing conflict, a data dictionary that lies).
Scored against an answer key: all 10 found, every gold number equal to the key or explained by a
logged decision, 45/45 quality checks at 0 errors, PBIP valid with 0 errors.

| Phase / decision | File | What it shows |
|---|---|---|
| Interview, all rounds (R1-1 … R4-3) | `saas-invoices/decision-log.md` | 23 decisions: detection SQL result → choice → consequence, plus details per decision |
| Phase 1 – schemas, bronze, load | `saas-invoices/sql/01_bronze.sql` | Schemas with a prefix, `raw_lines`, `load_bronze()` |
| Phase 2 – silver (R1-3, R1-4, R2-1 … R2-6) | `saas-invoices/sql/02_silver.sql` | Date/amount/boolean parsers, derived dates (R2-2 B), point-in-time price (R2-1), amount flags (R2-6), source conflict (R2-3), unpivot of wide targets |
| Phase 3 – gold (R2-4, R3-2, R3-6, R3-7) | `saas-invoices/sql/03_gold.sql` | Star schema, inferred members, complete-month flag, bridge with 1/n allocation, revenue status flag |
| Phase 4 – quality checks | `saas-invoices/sql/quality_checks.sql` | ERR rows that must return 0, INFO rows with accepted values |
| Phase 6 – parameters and connection | `saas-invoices/tmdl/expressions.tmdl` | `PgServer`, `PgDatabase`, shared `GoldSource` |
| Phase 7 – relationships | `saas-invoices/tmdl/relationships.tmdl` | 8 single-direction relationships: fact → dims, targets → region/date, bridge → account and manager |
| Phase 7 – date table (R3-2) | `saas-invoices/tmdl/dim_date.tmdl` | Date table with `is_complete_month` |
| Phase 7 – fact table | `saas-invoices/tmdl/fact_invoices.tmdl` | Import partition, typed columns, `///` descriptions |
| Phase 7 – many-to-many (R3-6) | `saas-invoices/tmdl/bridge_account_manager.tmdl` | Bridge table with unrounded allocation |
| Phase 7/8 – measures (R3-1, R3-3, R3-6, R3-7) | `saas-invoices/tmdl/_Measures.tmdl` | Revenue, latest complete month vs previous, allocated vs full credit |

### Changes from the scored run

- Phase 5 (security) is not included: the run used a pipeline-only helper. Use
  `references/sql-templates.md` → *Security*.
- Schema prefix shortened to `saas_`; the pooler host is a placeholder (`aws-0-<region>`); repo and
  project names removed.
- `bridge_account_manager.allocation` is stored unrounded (`numeric`, no `round(…, 5)`; TMDL
  `double`). The scored run used `numeric(6,5)` and lost 56.26 DKK to rounding; the decision log
  keeps the original numbers with a note.
- `02_silver.sql` builds `tmp_inv` as a temp table `on commit drop`. Lineage parsers can stop there;
  a comment in the file shows the chain by hand.
- Measure descriptions (`///`) are in English while the report is Danish (R4-3). Write descriptions
  in the report language in your own build.
