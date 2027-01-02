# Model decisions – example build (SaaS invoices)

Interview per `supabase-medallion-powerbi/references/decision-interview.md`. The pipeline runs without a
user in the loop; the user's standing rule is "use the skill's recommended option", so every question
below was detected with SQL first and then answered with the recommendation (or the fixed answer from the
pipeline rules). All numbers were measured on `saas_*` on 2026-10-30.

Schemas: `saas_bronze`, `saas_silver`, `saas_gold`.
Migrations: `sql/01_bronze.sql` … `sql/03_gold.sql`. Tests: `sql/quality_checks.sql`.

## Summary

This build is from before the template got the columns `Rejected` and `Migration to undo`. Use the template in
`references/decision-interview.md` for the columns; where options were rejected, they are under Details here.

| # | Decision | Evidence | Choice | Consequence | Implemented |
|---|---|---|---|---|---|
| R1-1 | Purpose and audience | Static generated test dataset, no refresh requirement | **A – demo/test** (fixed) | Correct, explainable numbers over automation | – |
| R1-2 | Grain of fact | 20,000 rows, 20,000 distinct invoice_id; 0 content duplicates | **One row per invoice line** | `fact_invoices` PK invoice_id | 0003 |
| R1-3 | Business keys / formats | All keys in one format (ACC-0000, PLN-0000, REG-000, AM-000); 0 orphans; invoice_date 4 formats + 100 empty; amount 10 patterns; is_autorenew 16 spellings | **Normalise/parse in silver** + unparsed/unmatched tests | 0 unparsed values, 0 unmatched keys | 0002 + checks 22–26 |
| R1-4 | History in dimensions | 0 duplicate keys in dims; plan prices versioned (8 of 12 plans, 27 versions) | **SCD1 dims + point-in-time price on fact** | `seat_price` on fact = price on invoice date | 0002/0003 |
| R1-5 | Refresh cadence | – | **One-off load** (fixed); manual rerun possible | No pg_cron | – |
| R1-6 | Schema names | `bronze/silver/gold`, `retail_*`, `mp_retail_s1_*`, `mp_hotel_s42_*` belong to other models | **A – prefix `saas_`** (fixed) | No other schema touched | 0001 |
| R2-1 | Historical prices | 8 plans changed price; 8,553 of 20,000 lines priced ≠ current list_price; seat_price = price history on the invoice date on 20,000/20,000 | **C – point-in-time price on fact** (in source; verified) | Revenue uses the invoiced price; list_price only descriptive | 0002 + check 34 |
| R2-2 | Missing / invalid dates | 100 empty + 60 after extract end (2026-10-12 … 2029-02-18, 127,971 DKK); invoice_id order = date order on 19,840/19,840 dated lines (0 breaks) | **B – derive from the neighbouring line, flag `invoice_date_derived`** | 160 lines (301,809 DKK revenue) placed in months instead of dropping out of time visuals; totals unchanged | 0002 + checks 27–30 |
| R2-3 | Source conflicts CRM vs Billing | 1,333 = 1,333 accounts matched; **182 region conflicts (13.7 %)**, 0 name conflicts | **A – CRM master, Billing kept in `region_billing`**, info check | Account region = CRM; conflicts visible on the DQ page | 0002 + INFO 106 |
| R2-4 | Unknown members | 0 account/plan/region ids missing from dims; 0 NULL keys | **Inferred member per id** (mechanism kept; 0 rows today) | 1,333 accounts, `is_inferred` = false for all | 0003 |
| R2-5 | Duplicates | 0 duplicate invoice_id, 0 identical lines; 410 account+plan+month pairs with > 1 line (random collisions, all with different invoice_id); bridge: 89 repeated account/manager pairs | **Fact: not applicable – checked. Bridge: one row per pair** | Bridge 2,314 → 2,225 rows; without it allocations would be wrong for 89 accounts | 0002 + check 8 |
| R2-6 | Amount anomalies | 80 negative (= −seats×price), 60 spikes (6.0–14.7×), 60 zero on Paid; 0 other mismatches; median ratio 1.00 | **A – flag (`amount_issue`), keep raw, exclude from revenue** | 200 lines (all Paid/Invoiced), 441,331 DKK expected value excluded from revenue | 0002/0003 |
| R3-1 | Non-additive counts | Accounts with revenue 1,333; sum over 4 plan tiers 4,767 | **A – keep, name precisely** ("Kunder med omsætning") | Breakdowns not summed | PBIP |
| R3-2 | Incomplete edge periods | First month 2024-05 starts on the 1st (complete); data ends 2026-09-05 (5 days, 119 lines, revenue/day 47,572 vs 36,842 in Aug) | **B – `is_complete_month` in dim_date** | Trend shows May 2024–Aug 2026; totals keep all | PBIP |
| R3-3 | Current month | Data ends 2026-09-05 | **Latest complete month** = Aug 2026 vs Jul 2026 | 1,142,112.53 vs 1,243,610.38 (−8.2 %) | PBIP |
| R3-4 | Units | DKK; 13.97 – 7,565.60 DKK per valid line, total 35.7 m | **Amounts in mio. DKK (cards/bars), counts whole, % one decimal** | Formatting defaults applied | PBIP |
| R3-5 | Unsupported KPIs | MRR targets per region/month exist (198 cells); no cost, churn dates or contract end | **Substitute**: target attainment on complete months; no margin/churn KPIs | Stated in hand-over | PBIP |
| R3-6 | Many-to-many credit | 2,225 pairs; 678 accounts with 2–3 managers; naive 59,689,463 (+67 %) vs allocated 35,738,724 vs true 35,738,780 (see note under Details) | **A – allocated 1/n** (+ full-credit measure separately named) | Per-manager revenue sums to the total (56 DKK rounding) | 0003 + PBIP |
| R3-7 | Revenue statuses | Paid 15,094 / 30,925,907 (75.4 %); Invoiced 2,330 / 4,812,873 (11.7 %); Refunded 1,605 / 3,337,755 (8.1 %); Trial 971 / 1,946,485 (4.7 %) | **A – revenue = Paid + Invoiced; Refunded and Trial excluded and shown separately** | Omsætning 35,738,779.91 (incl. all statuses would be 41,023,020, +14.8 %) | 0003 + PBIP |
| R4-1 | Repo visibility | Setup repo is private (fixed); project ref and pooler host appear in committed files | **A – private repo** (already) | Identifiers stay in history; no passwords in any file | – |
| R4-2 | Password and access | powerbi_reader shared, read-only | **User holds the password** (fixed); never set or stored | Sign in as `powerbi_reader.<project-ref>` | – |
| R4-3 | Documentation | – | **Danish, for the user** (fixed) | Danish user guide in `expected-values.md`; technical logs in English | docs |

Decisions logged: **23** (R1-1…R1-6, R2-1…R2-6, R3-1…R3-7, R4-1…R4-3), plus the extract-end rule under R2-2.

## Details per question

### Round 1

**R1-1 Purpose and audience.** Fixed answer A – demo/test. Static generated export (CRM + Billing), one-off
load. Consequence: no scheduling or monitoring; every number must be explainable from the source.

**R1-2 Grain.** Detection: `select invoice_id, count(*) … having count(*) > 1` → 0 rows; 20,000 distinct
invoice_id. Options: per line · per account-month · per account. Choice: **per invoice line** (lowest grain).

**R1-3 Keys and formats.** Detection: regex classes per column.
- Keys: account_id `ACC-9999` 20,000/20,000 in the fact, 1,333 in CRM, Billing and bridge; plan_id `PLN-9999`;
  region_id `REG-999`; manager `AM-999`. No key normalisation needed. Join test: 0 unmatched in all 4 joins.
- invoice_date: `yyyy-mm-dd` 5,143 · `dd.mm.yyyy` 5,017 · `Mon d yyyy`/`Mon dd yyyy` 4,931 · `yyyymmdd` 4,809 ·
  empty 100. `dd.mm.yyyy`: second part never > 12 (0 rows), first part covers 01–31 → day.month.
- amount: `0.00` 7,037 · `0.00 DKK` 5,058 · `0,000.00` 2,981 · `0.000,00` 2,915 · `0,00` 1,929 · negatives in 5
  of these shapes (80). All have 2 decimals, so a trailing `,dd` is a decimal comma.
- is_autorenew: 16 spellings (`true/True/TRUE/T/YES/yes/Y/1`, `false/False/FALSE/F/NO/no/N/0`).
- Options: normalise in silver · map table · accept unknown. Choice: **parse in silver** with tests 24–26 (0).

**R1-4 History.** 0 duplicate keys in every dimension. `hist_plan_prices`: 27 versions for 12 plans, 8 plans
with > 1 price, 0 gaps/overlaps. Choice: SCD1 dimensions + point-in-time price on the fact (see R2-1).

**R1-5 Refresh.** Fixed: one-off load. Rerun = `call saas_bronze.load_bronze(); call saas_silver.load_silver(); call saas_gold.load_gold();` → Refresh in Power BI.

**R1-6 Schemas.** Detection: `bronze`, `silver`, `gold`, `retail_*`, `mp_retail_s1_*`, `mp_hotel_s42_*` exist.
Choice A (fixed): prefix `saas_`.

### Round 2

**R2-1 Historical prices.** 8 of 12 plans changed price. seat_price on the invoice line equals the price-history
version valid on the invoice date for 20,000 of 20,000 lines (also for the 160 lines with a derived date);
8,553 lines differ from today's `list_price`. Options: A current price · B SCD2 · C price on the fact.
Choice **C** – already delivered by the source; verified by check 34. `dim_plan.list_price` is descriptive only.

**R2-2 Missing / invalid dates.** 100 lines without invoice_date (220,111 DKK amount); 60 lines dated after the
extract end, 2 in Oct 2026 and 58 from 2026-11-07 to 2029-02-18 (127,971.23 DKK). Extract end rule: the last date
before the first gap of > 7 days in the distinct invoice dates → **2026-09-05** (the dense daily series; the
next date is 2026-10-12, 37 days later). Pattern: invoice_id order follows invoice_date order on all 19,840
correctly dated lines (0 breaks). For 92 of the 100 missing lines the previous and next dated line fall on the
same day; for 8 they are one day apart.
Options: A leave empty · B derive and flag · C drop. Choice **B**: date of the previous valid line (else the
next), `invoice_date_derived = true`, source value kept in `invoice_date_status` (missing/future). Effect: no line
drops out of time visuals; derived lines carry 301,808.80 DKK of revenue. All 60 future lines land on dates
≤ 2026-09-01, and their seat_price matches the price list on the derived date (a second confirmation).

**R2-3 CRM vs Billing.** 1,333 accounts in both; region differs for **182 (13.7 %)**; name differs 0.
Options: A CRM master · B Billing master · C unknown. Choice **A** (accounts are created in the CRM; the
dictionary marks dim_accounts as CRM). Billing value kept as `region_billing`, flag `region_conflict`.

**R2-4 Unknown members.** 0 invoice lines with an account/plan/region id missing from its dimension; 0 NULL keys.
The inferred-member mechanism is in `load_gold()` (0 rows today). Not applicable – checked.

**R2-5 Duplicates.** Fact: 0 duplicate invoice_id; 0 identical lines (all columns except id). 410 account+plan+month
combinations have > 1 line; this matches random collisions (≈ 445 expected for 20,000 lines over 16,000
account×plan pairs and 28 months) and the lines differ in id/seats/date → kept as separate lines.
Bridge: 2,314 rows, 89 repeated (account, manager) pairs, 0 name variants per manager id. Choice: one bridge row
per pair (`group by`); the fact needs no dedupe.

**R2-6 Amount anomalies.** Ratio amount / (seats × seat_price): exactly 1 on 19,800 lines, median 1.00.
80 negative (all = −expected), 60 spikes (6.0–14.7× expected), 60 zero on Paid. 0 other mismatches. 0 missing.
Options: A flag and exclude · B repair · C delete. Choice **A**: `amount_issue`, raw amount kept, revenue =
amount only when ok. All 200 are Paid/Invoiced lines; excluded expected value (seats × seat_price) 441,330.50 DKK (source
amounts: −159,398.10 negative, 1,334,992.08 spikes, 0 on the zero lines whose expected value is 148,593.31). The dictionary claims ~0.3 % suspicious amounts;
measured **1.0 %** (200 of 20,000).

### Round 3

**R3-1 Non-additive counts.** 1,333 accounts with revenue; summed over plan tiers 4,767 (accounts buy several
plans). Choice A: measure named "Kunder med omsætning", described as not additive.

**R3-2 Incomplete periods.** First month May 2024 starts 2024-05-01 (complete). Last month Sep 2026 has 5 days
(1–5), 119 lines, revenue/day 47,572 vs 36,842 in Aug – a cut-off extract, not a collapse. Choice B:
`is_complete_month` in dim_date; trend measure `Omsætning (hele måneder)`.

**R3-3 Current month.** Latest complete month **Aug 2026: 1,142,112.53**; month before **Jul 2026: 1,243,610.38**
(−8.2 %).

**R3-4 Units.** Choice: mio. DKK with 2 decimals on revenue cards and 1 decimal on bar labels, counts whole,
percentages one decimal.

**R3-5 Unsupported KPIs.** No cost (no margin), no cancellation/churn dates, no contract end. Supported substitute:
MRR target attainment (`Målopfyldelse %`, complete months only), refund share, auto-renew share.

**R3-6 Many-to-many.** 655 accounts with 1 manager, 464 with 2, 214 with 3. Naive join 59,689,463.44 (+67 %),
allocated 35,738,723.65, true total 35,738,779.91 (difference 56.26 = rounding of 1/3). *Fixed in this example: `allocation` is now stored unrounded, so the allocated total equals the true total.* Choice A + a separately
named full-credit measure.

**R3-7 Revenue statuses.** Dictionary: Paid = paid; Invoiced = invoice sent, not yet paid; Refunded = paid and
refunded; Trial = free trial. Refunded and Trial lines carry amounts (5,284,240 DKK on valid lines).
Choice **A**: revenue = Paid + Invoiced (billed MRR); Refunded and Trial excluded (`is_revenue_status = false`)
and shown as separate measures; all statuses only as "Fakturaværdi (alle statusser)". Paid-only is available as
"Betalt omsætning".

### Round 4

**R4-1** Fixed: the repo is private. Detection: project ref and pooler host found in committed files. No password in any file. **R4-2** Fixed: the user holds the `powerbi_reader` password; it was not set,
asked for or written. **R4-3** Fixed: Danish, for the user.

## Operational notes

- Load: `psql \copy` as `pipeline_loader` into a session temp table, then `insert` into `raw_lines` (RLS blocks
  `COPY FROM` for non-owners). loader grant before, revoke after; staging files deleted.
