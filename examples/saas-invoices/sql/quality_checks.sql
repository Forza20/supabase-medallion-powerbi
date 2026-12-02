-- Example (SaaS invoices) – quality checks. Every ERR row must return 0. INFO rows are tracked, accepted values.
-- Expected values are computed on the layer the check reads (skill Phase 4).
select * from (
-- ---------- row counts per layer ----------
select 1 as no, 'ERR' as kind, 'raw_lines = CSV lines (25,051 incl. headers)' as check_name,
       abs((select count(*) from saas_bronze.raw_lines) - 25051) as result
union all select 2, 'ERR', 'raw_lines: fields per line <> header width',
       (select count(*) from saas_bronze.raw_lines where line_no > 1 and cardinality(saas_bronze.split_csv_line(line)) <>
          case file_name when 'fact_invoices' then 10 when 'dim_accounts' then 5 when 'billing_accounts' then 3 when 'dim_plans' then 4
                         when 'hist_plan_prices' then 4 when 'dim_regions' then 4 when 'bridge_account_managers' then 3 else 14 end)
union all select 3, 'ERR', 'bronze tables = raw_lines - header per file',
       (select count(*) from (
          select 'fact_invoices' f, (select count(*) from saas_bronze.fact_invoices) n union all
          select 'dim_accounts', (select count(*) from saas_bronze.dim_accounts) union all
          select 'billing_accounts', (select count(*) from saas_bronze.billing_accounts) union all
          select 'dim_plans', (select count(*) from saas_bronze.dim_plans) union all
          select 'hist_plan_prices', (select count(*) from saas_bronze.hist_plan_prices) union all
          select 'dim_regions', (select count(*) from saas_bronze.dim_regions) union all
          select 'bridge_account_managers', (select count(*) from saas_bronze.bridge_account_managers) union all
          select 'wide_mrr_targets', (select count(*) from saas_bronze.wide_mrr_targets)) b
        join (select file_name, count(*) - 1 as n from saas_bronze.raw_lines group by 1) r on r.file_name = b.f
        where r.n <> b.n)
union all select 4, 'ERR', 'silver.invoices = bronze.fact_invoices (no rows dropped)',
       abs((select count(*) from saas_silver.invoices) - (select count(*) from saas_bronze.fact_invoices))
union all select 5, 'ERR', 'gold.fact_invoices = silver.invoices',
       abs((select count(*) from saas_gold.fact_invoices) - (select count(*) from saas_silver.invoices))
union all select 6, 'ERR', 'silver.accounts = bronze.dim_accounts',
       abs((select count(*) from saas_silver.accounts) - (select count(*) from saas_bronze.dim_accounts))
union all select 7, 'ERR', 'gold.dim_account = silver accounts + inferred',
       abs((select count(*) from saas_gold.dim_account) - (select count(*) from saas_silver.accounts)
           - (select count(*) from saas_gold.dim_account where is_inferred))
union all select 8, 'ERR', 'silver.account_managers + repeated pairs = bronze bridge',
       abs((select count(*) from saas_bronze.bridge_account_managers)
           - (select count(*) from saas_silver.account_managers)
           - (select count(*) - count(distinct (account_id, account_manager_id)) from saas_bronze.bridge_account_managers))
union all select 9, 'ERR', 'mrr_targets = filled cells in wide file',
       abs((select count(*) from saas_silver.mrr_targets)
           - (select count(*) from saas_bronze.wide_mrr_targets t
              cross join lateral (values (t.jan), (t.feb), (t.mar), (t.apr), (t.may), (t.jun), (t.jul), (t.aug), (t.sep), (t.oct), (t.nov), (t.dec)) v(x)
              where v.x is not null))
union all select 10, 'ERR', 'gold.fact_mrr_targets = silver.mrr_targets',
       abs((select count(*) from saas_gold.fact_mrr_targets) - (select count(*) from saas_silver.mrr_targets))
-- ---------- keys ----------
union all select 11, 'ERR', 'dim_account: duplicate/NULL key or id',
       (select count(*) - count(distinct account_key) + count(*) - count(distinct account_id) + count(*) filter (where account_key is null) from saas_gold.dim_account)
union all select 12, 'ERR', 'dim_plan: duplicate/NULL key or id',
       (select count(*) - count(distinct plan_key) + count(*) - count(distinct plan_id) + count(*) filter (where plan_key is null) from saas_gold.dim_plan)
union all select 13, 'ERR', 'dim_region: duplicate/NULL key or id',
       (select count(*) - count(distinct region_key) + count(*) - count(distinct region_id) + count(*) filter (where region_key is null) from saas_gold.dim_region)
union all select 14, 'ERR', 'dim_account_manager: duplicate/NULL key or id',
       (select count(*) - count(distinct account_manager_key) + count(*) - count(distinct account_manager_id) from saas_gold.dim_account_manager)
union all select 15, 'ERR', 'fact_invoices: duplicate invoice_id',
       (select count(*) - count(distinct invoice_id) from saas_gold.fact_invoices)
union all select 16, 'ERR', 'fact_invoices: orphan account_key',
       (select count(*) from saas_gold.fact_invoices f left join saas_gold.dim_account d using (account_key) where d.account_key is null)
union all select 17, 'ERR', 'fact_invoices: orphan plan_key',
       (select count(*) from saas_gold.fact_invoices f left join saas_gold.dim_plan d using (plan_key) where d.plan_key is null)
union all select 18, 'ERR', 'fact_invoices: orphan region_key',
       (select count(*) from saas_gold.fact_invoices f left join saas_gold.dim_region d using (region_key) where d.region_key is null)
union all select 19, 'ERR', 'bridge: orphan account/manager key',
       (select count(*) from saas_gold.bridge_account_manager b
        where not exists (select 1 from saas_gold.dim_account a where a.account_key = b.account_key)
           or not exists (select 1 from saas_gold.dim_account_manager m where m.account_manager_key = b.account_manager_key))
union all select 20, 'ERR', 'bridge: allocation does not sum to 1 per account',
       (select count(*) from (select account_key from saas_gold.bridge_account_manager group by 1 having abs(sum(allocation) - 1) > 0.0001) x)
union all select 21, 'ERR', 'fact_mrr_targets: orphan region_key',
       (select count(*) from saas_gold.fact_mrr_targets t left join saas_gold.dim_region d using (region_key) where d.region_key is null)
union all select 22, 'ERR', 'silver.invoices: unmatched account/plan/region id',
       (select count(*) from saas_silver.invoices i
        where not exists (select 1 from saas_silver.accounts a where a.account_id = i.account_id)
           or not exists (select 1 from saas_silver.plans p where p.plan_id = i.plan_id)
           or not exists (select 1 from saas_silver.regions r where r.region_id = i.region_id))
union all select 23, 'ERR', 'bridge: account id not in CRM',
       (select count(*) from saas_silver.account_managers m where not exists (select 1 from saas_silver.accounts a where a.account_id = m.account_id))
-- ---------- parsing ----------
union all select 24, 'ERR', 'invoice_date: present but unparsable',
       (select count(*) from saas_silver.invoices where invoice_date_raw is not null and invoice_date_format = 'unknown')
union all select 25, 'ERR', 'amount: present but unparsable',
       (select count(*) from saas_silver.invoices where amount_raw is not null and amount is null)
union all select 26, 'ERR', 'is_autorenew: present but unmapped',
       (select count(*) from saas_silver.invoices where is_autorenew_raw is not null and is_autorenew is null)
union all select 27, 'ERR', 'fact_invoices: NULL invoice_date after derivation',
       (select count(*) from saas_gold.fact_invoices where invoice_date is null)
union all select 28, 'ERR', 'fact_invoices: invoice_date after extract end 2026-09-05',
       (select count(*) from saas_gold.fact_invoices where invoice_date > date '2026-09-05')
union all select 29, 'ERR', 'derived flag <> (status missing/future)',
       (select count(*) from saas_gold.fact_invoices where invoice_date_derived <> (invoice_date_status <> 'ok'))
union all select 30, 'ERR', 'invoice_id order breaks date order (all rows incl. derived)',
       (select count(*) from (select invoice_date, lag(invoice_date) over (order by invoice_id) p from saas_gold.fact_invoices) x where invoice_date < p)
-- ---------- business rules ----------
union all select 31, 'ERR', 'revenue set on a flagged amount',
       (select count(*) from saas_gold.fact_invoices where amount_issue <> 'ok' and revenue is not null)
union all select 32, 'ERR', 'revenue rows: amount <> seats x seat_price',
       (select count(*) from saas_gold.fact_invoices where revenue is not null and revenue <> expected_amount)
union all select 33, 'ERR', 'amount_issue = mismatch (unclassified difference)',
       (select count(*) from saas_silver.invoices where amount_issue = 'mismatch')
union all select 34, 'ERR', 'seat_price <> price list on the invoice date (point-in-time)',
       (select count(*) from saas_silver.invoices where seat_price is distinct from price_list_at_date)
union all select 35, 'ERR', 'is_revenue_status <> status in (Paid, Invoiced)',
       (select count(*) from saas_gold.fact_invoices where is_revenue_status <> (status in ('Paid', 'Invoiced')))
union all select 36, 'ERR', 'unexpected status value',
       (select count(*) from saas_gold.fact_invoices where status not in ('Paid', 'Invoiced', 'Refunded', 'Trial'))
union all select 37, 'ERR', 'negative seats/seat_price',
       (select count(*) from saas_gold.fact_invoices where seats <= 0 or seat_price <= 0)
union all select 38, 'ERR', 'price history: overlap or gap between versions',
       (select count(*) from (select valid_to, lead(valid_from) over (partition by plan_id order by valid_from) nf from saas_silver.plan_prices) x
        where nf is not null and nf <> valid_to + 1)
union all select 39, 'ERR', 'list_price <> current price-history version',
       (select count(*) from saas_silver.plans p join saas_silver.plan_prices h on h.plan_id = p.plan_id and h.valid_to is null
        where p.list_price <> h.price)
union all select 40, 'ERR', 'bridge allocated revenue differs from true total by > 100 DKK (rounding)',
       (select case when abs((select sum(f.revenue * b.allocation) from saas_gold.fact_invoices f join saas_gold.bridge_account_manager b using (account_key) where f.is_revenue_status)
                       - (select sum(f.revenue) from saas_gold.fact_invoices f where f.is_revenue_status
                          and exists (select 1 from saas_gold.bridge_account_manager b where b.account_key = f.account_key))) > 100 then 1 else 0 end)
union all select 41, 'ERR', 'data_quality rows <> 13',
       abs((select count(*) from saas_gold.data_quality) - 13)
-- ---------- distinct values of standardised columns ----------
union all select 42, 'ERR', 'segment outside (SMB, Mid-market, Enterprise)',
       (select count(*) from saas_gold.dim_account where segment not in ('SMB', 'Mid-market', 'Enterprise'))
union all select 43, 'ERR', 'region outside (North, South, East, West, Central)',
       (select count(*) from saas_gold.dim_account where region not in ('North', 'South', 'East', 'West', 'Central'))
union all select 44, 'ERR', 'plan_tier outside (Starter, Growth, Pro, Enterprise)',
       (select count(*) from saas_gold.dim_plan where plan_tier not in ('Starter', 'Growth', 'Pro', 'Enterprise'))
union all select 45, 'ERR', 'amount_issue outside known values',
       (select count(*) from saas_gold.fact_invoices where amount_issue not in ('ok', 'negative', 'spike (>5x expected)', 'zero on revenue status', 'missing', 'mismatch'))
-- ---------- INFO (accepted, explained in docs/data-quality.md) ----------
union all select 101, 'INFO', 'amount flagged negative', (select count(*) from saas_silver.invoices where amount_issue = 'negative')
union all select 102, 'INFO', 'amount flagged spike (>5x)', (select count(*) from saas_silver.invoices where amount_issue = 'spike (>5x expected)')
union all select 103, 'INFO', 'amount flagged zero on revenue status', (select count(*) from saas_silver.invoices where amount_issue = 'zero on revenue status')
union all select 104, 'INFO', 'invoice_date missing in source (derived)', (select count(*) from saas_silver.invoices where invoice_date_status = 'missing')
union all select 105, 'INFO', 'invoice_date in the future in source (derived)', (select count(*) from saas_silver.invoices where invoice_date_status = 'future')
union all select 106, 'INFO', 'region differs CRM vs Billing (CRM wins)', (select count(*) from saas_silver.accounts where region_conflict)
union all select 107, 'INFO', 'repeated bridge pairs removed', (select count(*) - count(distinct (account_id, account_manager_id)) from saas_bronze.bridge_account_managers)
union all select 108, 'INFO', 'empty MRR target cells', (select count(*) * 12 from saas_bronze.wide_mrr_targets) - (select count(*) from saas_silver.mrr_targets)
union all select 109, 'INFO', 'lines on non-revenue status (Refunded, Trial)', (select count(*) from saas_gold.fact_invoices where not is_revenue_status)
union all select 110, 'INFO', 'inferred accounts', (select count(*) from saas_gold.dim_account where is_inferred)
union all select 111, 'INFO', 'accounts with more than one manager', (select count(*) from (select account_key from saas_gold.bridge_account_manager group by 1 having count(*) > 1) x)
union all select 112, 'INFO', 'lines in incomplete last month (2026-09)', (select count(*) from saas_gold.fact_invoices where invoice_date >= date '2026-09-01')
) q order by no;
