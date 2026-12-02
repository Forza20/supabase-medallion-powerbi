-- Example (SaaS invoices) – gold layer (star schema), tables filled by load_gold()
-- Decisions: docs/model-decisions.md (R1-2 grain = invoice line, R2-1 seat_price on fact (point-in-time),
--            R2-2 derived dates flagged, R2-4 inferred members, R2-6 revenue only for amount_issue = 'ok',
--            R3-6 bridge allocation 1/n, R3-7 revenue statuses = Paid + Invoiced)
-- Rerun: call saas_silver.load_silver(); call saas_gold.load_gold();

create table if not exists saas_gold.dim_account (
    account_key     int primary key,
    account_id      text not null unique,
    account_name    text not null,
    segment         text not null,
    region          text not null,               -- CRM master (R2-3)
    region_billing  text,
    region_conflict boolean not null,
    signup_date     date,
    is_inferred     boolean not null
);

create table if not exists saas_gold.dim_plan (
    plan_key   int primary key,
    plan_id    text not null unique,
    plan_name  text not null,
    plan_tier  text not null,
    list_price numeric(12,2)                      -- current list price
);

create table if not exists saas_gold.dim_region (
    region_key  int primary key,
    region_id   text not null unique,
    region_name text not null,
    city        text not null,
    country     text not null
);

create table if not exists saas_gold.dim_account_manager (
    account_manager_key  int primary key,
    account_manager_id   text not null unique,
    account_manager_name text not null
);

create table if not exists saas_gold.bridge_account_manager (
    account_key         int not null references saas_gold.dim_account (account_key),
    account_manager_key int not null references saas_gold.dim_account_manager (account_manager_key),
    allocation          numeric not null,         -- 1 / managers per account, unrounded
    primary key (account_key, account_manager_key)
);

create table if not exists saas_gold.fact_invoices (
    invoice_id           text primary key,
    invoice_date         date not null,
    invoice_date_status  text not null,           -- ok / missing / future (source value)
    invoice_date_derived boolean not null,        -- true: date taken from the neighbouring invoice line (R2-2)
    account_key          int not null references saas_gold.dim_account (account_key),
    plan_key             int not null references saas_gold.dim_plan (plan_key),
    region_key           int not null references saas_gold.dim_region (region_key),
    status               text not null,
    is_revenue_status    boolean not null,        -- status in ('Paid', 'Invoiced') (R3-7)
    is_autorenew         boolean,
    seats                int,
    seat_price           numeric(12,2),           -- point-in-time price (= hist_plan_prices on the invoice date)
    expected_amount      numeric(14,2),           -- seats x seat_price
    amount               numeric(14,2),           -- source amount, unchanged
    amount_issue         text not null,
    revenue              numeric(14,2)            -- amount when amount_issue = 'ok', else null (all statuses)
);
create index if not exists fact_invoices_account_key_idx  on saas_gold.fact_invoices (account_key);
create index if not exists fact_invoices_plan_key_idx     on saas_gold.fact_invoices (plan_key);
create index if not exists fact_invoices_region_key_idx   on saas_gold.fact_invoices (region_key);
create index if not exists fact_invoices_invoice_date_idx on saas_gold.fact_invoices (invoice_date);

create table if not exists saas_gold.fact_mrr_targets (
    region_key    int  not null references saas_gold.dim_region (region_key),
    month_start   date not null,
    target_amount numeric(14,2) not null,
    primary key (region_key, month_start)
);

create table if not exists saas_gold.data_quality (
    rule_no         int primary key,
    rule_name       text not null,
    table_name      text not null,
    column_name     text not null,
    rows_affected   int  not null,
    amount_affected numeric(14,2),
    handling        text not null
);

do $$
declare t text;
begin
  foreach t in array array['dim_account','dim_plan','dim_region','dim_account_manager','bridge_account_manager',
                           'fact_invoices','fact_mrr_targets','data_quality'] loop
    execute format('alter table saas_gold.%I enable row level security', t);
  end loop;
end $$;

create or replace procedure saas_gold.load_gold()
language plpgsql
set search_path = ''
as $$
begin
    truncate saas_gold.fact_invoices, saas_gold.fact_mrr_targets, saas_gold.bridge_account_manager,
             saas_gold.dim_account, saas_gold.dim_plan, saas_gold.dim_region,
             saas_gold.dim_account_manager, saas_gold.data_quality;

    -- Accounts incl. one inferred member per account id that invoices carry but CRM lacks (R2-4; 0 measured)
    insert into saas_gold.dim_account (account_key, account_id, account_name, segment, region, region_billing,
                                             region_conflict, signup_date, is_inferred)
    select row_number() over (order by i.account_id)  as account_key,
           i.account_id                               as account_id,
           coalesce(a.account_name, 'Unknown account') as account_name,
           coalesce(a.segment, 'n/a')                 as segment,
           coalesce(a.region, 'n/a')                  as region,
           a.region_billing                           as region_billing,
           coalesce(a.region_conflict, false)         as region_conflict,
           a.signup_date                              as signup_date,
           i.inferred                                 as is_inferred
    from (select a.account_id, false as inferred from saas_silver.accounts a
          union
          select distinct v.account_id, true from saas_silver.invoices v
          where v.account_id is not null
            and not exists (select 1 from saas_silver.accounts a where a.account_id = v.account_id)) i
    left join saas_silver.accounts a on a.account_id = i.account_id;

    insert into saas_gold.dim_plan (plan_key, plan_id, plan_name, plan_tier, list_price)
    select row_number() over (order by p.plan_id) as plan_key,
           p.plan_id    as plan_id,
           p.plan_name  as plan_name,
           p.plan_tier  as plan_tier,
           p.list_price as list_price
    from saas_silver.plans p;

    insert into saas_gold.dim_region (region_key, region_id, region_name, city, country)
    select row_number() over (order by r.region_id) as region_key,
           r.region_id   as region_id,
           r.region_name as region_name,
           r.city        as city,
           r.country     as country
    from saas_silver.regions r;

    insert into saas_gold.dim_account_manager (account_manager_key, account_manager_id, account_manager_name)
    select row_number() over (order by m.account_manager_id) as account_manager_key,
           m.account_manager_id   as account_manager_id,
           m.account_manager_name as account_manager_name
    from (select account_manager_id, min(account_manager_name) as account_manager_name
          from saas_silver.account_managers group by account_manager_id) m;

    insert into saas_gold.bridge_account_manager (account_key, account_manager_key, allocation)
    select a.account_key         as account_key,
           m.account_manager_key as account_manager_key,
           1.0 / count(*) over (partition by a.account_key) as allocation
    from saas_silver.account_managers b
    join saas_gold.dim_account         a on a.account_id         = b.account_id
    join saas_gold.dim_account_manager m on m.account_manager_id = b.account_manager_id;

    insert into saas_gold.fact_invoices (invoice_id, invoice_date, invoice_date_status, invoice_date_derived,
        account_key, plan_key, region_key, status, is_revenue_status, is_autorenew, seats, seat_price,
        expected_amount, amount, amount_issue, revenue)
    select s.invoice_id                                       as invoice_id,
           s.invoice_date                                     as invoice_date,
           s.invoice_date_status                              as invoice_date_status,
           s.invoice_date_derived                             as invoice_date_derived,
           a.account_key                                      as account_key,
           p.plan_key                                         as plan_key,
           r.region_key                                       as region_key,
           s.status                                           as status,
           s.status in ('Paid', 'Invoiced')                   as is_revenue_status,
           s.is_autorenew                                     as is_autorenew,
           s.seats                                            as seats,
           s.seat_price                                       as seat_price,
           s.expected_amount                                  as expected_amount,
           s.amount                                           as amount,
           s.amount_issue                                     as amount_issue,
           case when s.amount_issue = 'ok' then s.amount end  as revenue
    from saas_silver.invoices s
    join saas_gold.dim_account a on a.account_id = s.account_id
    join saas_gold.dim_plan    p on p.plan_id    = s.plan_id
    join saas_gold.dim_region  r on r.region_id  = s.region_id;

    insert into saas_gold.fact_mrr_targets (region_key, month_start, target_amount)
    select r.region_key    as region_key,
           t.month_start   as month_start,
           t.target_amount as target_amount
    from saas_silver.mrr_targets t
    join saas_gold.dim_region r on r.region_id = t.region_id;

    -- Data-quality page: one row per rule
    insert into saas_gold.data_quality (rule_no, rule_name, table_name, column_name, rows_affected, amount_affected, handling)
    select 1, 'Negative amount (= -seats x seat_price)', 'fact_invoices', 'amount',
           count(*)::int, sum(amount), 'Flagged amount_issue = negative; excluded from revenue'
    from saas_silver.invoices where amount_issue = 'negative'
    union all
    select 2, 'Amount spike (> 5x seats x seat_price)', 'fact_invoices', 'amount',
           count(*)::int, sum(amount), 'Flagged amount_issue = spike; excluded from revenue'
    from saas_silver.invoices where amount_issue = 'spike (>5x expected)'
    union all
    select 3, 'Zero amount on Paid/Invoiced line', 'fact_invoices', 'amount',
           count(*)::int, sum(expected_amount), 'Flagged amount_issue = zero on revenue status; excluded (amount = expected value lost)'
    from saas_silver.invoices where amount_issue = 'zero on revenue status'
    union all
    select 4, 'Missing invoice_date', 'fact_invoices', 'invoice_date',
           count(*)::int, sum(amount) filter (where amount_issue = 'ok' and status in ('Paid', 'Invoiced')),
           'Date derived from the neighbouring invoice line (ids are in date order); invoice_date_derived = true'
    from saas_silver.invoices where invoice_date_status = 'missing'
    union all
    select 5, 'Future invoice_date (after extract end 2026-09-05)', 'fact_invoices', 'invoice_date',
           count(*)::int, sum(amount) filter (where amount_issue = 'ok' and status in ('Paid', 'Invoiced')),
           'Source date replaced by the neighbouring line''s date; invoice_date_derived = true'
    from saas_silver.invoices where invoice_date_status = 'future'
    union all
    select 6, 'Date format variants (invoice_date not yyyy-mm-dd)', 'fact_invoices', 'invoice_date',
           count(*) filter (where invoice_date_format not in ('yyyy-mm-dd', 'missing'))::int, null::numeric,
           'Parsed from 4 formats in silver; 0 unparsable'
    from saas_silver.invoices
    union all
    select 7, 'Amount format variants (not plain 0.00)', 'fact_invoices', 'amount',
           count(*) filter (where amount_raw !~ '^-?\d+\.\d{2}$')::int, null::numeric,
           'Parsed (thousand separators, decimal comma, DKK suffix)'
    from saas_silver.invoices
    union all
    select 8, 'Boolean spelling variants (is_autorenew)', 'fact_invoices', 'is_autorenew',
           count(*) filter (where is_autorenew_raw not in ('true', 'false'))::int, null::numeric,
           '16 spellings mapped to true/false'
    from saas_silver.invoices
    union all
    select 9, 'Region differs CRM vs Billing', 'dim_accounts / billing_accounts', 'region',
           count(*) filter (where region_conflict)::int, null::numeric, 'CRM is master; Billing value kept in region_billing'
    from saas_silver.accounts
    union all
    select 10, 'Repeated account/manager pairs in bridge', 'bridge_account_managers', 'account_id, account_manager_id',
           ((select count(*) from saas_bronze.bridge_account_managers) - (select count(*) from saas_silver.account_managers))::int,
           null::numeric, 'One row per pair; allocation 1/n per account'
    union all
    select 11, 'Empty MRR target cells', 'wide_mrr_targets', 'jan..dec',
           ((select count(*) from saas_bronze.wide_mrr_targets) * 12 - (select count(*) from saas_silver.mrr_targets))::int,
           null::numeric, 'Dropped when unpivoting (no target, not 0)'
    union all
    select 12, 'Amount on non-revenue status (Refunded, Trial)', 'fact_invoices', 'status',
           count(*)::int, sum(revenue), 'Kept as rows; not counted as revenue (is_revenue_status = false)'
    from saas_gold.fact_invoices where status in ('Refunded', 'Trial')
    union all
    select 13, 'Incomplete last month (data ends before month end)', 'fact_invoices', 'invoice_date',
           count(*)::int, sum(revenue) filter (where is_revenue_status),
           'Kept in totals; is_complete_month flag in dim_date for trends'
    from saas_gold.fact_invoices
    where invoice_date >= (select date_trunc('month', max(invoice_date))::date from saas_gold.fact_invoices
                           having max(invoice_date) < (date_trunc('month', max(invoice_date)) + interval '1 month - 1 day')::date);
end;
$$;
