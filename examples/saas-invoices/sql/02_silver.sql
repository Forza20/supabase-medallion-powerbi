-- Example (SaaS invoices) – silver layer (clean and standardise)
-- Decisions: docs/model-decisions.md (R1-3 formats, R2-1 point-in-time price, R2-2 derived dates,
--            R2-3 CRM master for region, R2-5 bridge duplicate pairs, R2-6 flag amounts)
-- Rerun: call saas_silver.load_silver();

-- ---------- parsing helpers ----------
-- invoice_date: 4 formats in the source (yyyy-mm-dd, yyyymmdd, dd.mm.yyyy, "Mon d yyyy"/"Mon dd yyyy") + empty.
-- dd.mm.yyyy checked: the second part is never > 12, so it is day.month.
create or replace function saas_silver.parse_date(p text) returns date
language sql immutable set search_path = '' as $$
  select case when p ~ '^\d{4}-\d{2}-\d{2}$'         then to_date(p, 'YYYY-MM-DD')
              when p ~ '^\d{8}$'                     then to_date(p, 'YYYYMMDD')
              when p ~ '^\d{2}\.\d{2}\.\d{4}$'       then to_date(p, 'DD.MM.YYYY')
              when p ~ '^[A-Za-z]{3} \d{1,2} \d{4}$' then to_date(p, 'Mon DD YYYY') end
$$;

create or replace function saas_silver.date_format(p text) returns text
language sql immutable set search_path = '' as $$
  select case when p is null                         then 'missing'
              when p ~ '^\d{4}-\d{2}-\d{2}$'         then 'yyyy-mm-dd'
              when p ~ '^\d{8}$'                     then 'yyyymmdd'
              when p ~ '^\d{2}\.\d{2}\.\d{4}$'       then 'dd.mm.yyyy'
              when p ~ '^[A-Za-z]{3} \d{1,2} \d{4}$' then 'Mon d yyyy'
              else 'unknown' end
$$;

-- amount: 1063.68 / 1,063.68 / 1.063,68 / 1063,68 / "1063.68 DKK" (+ negatives); always 2 decimals,
-- so a trailing ",dd" is a decimal comma
create or replace function saas_silver.parse_amount(p text) returns numeric
language sql immutable set search_path = '' as $$
  select case when s ~ ',\d{2}$' then replace(replace(s, '.', ''), ',', '.')
              else replace(s, ',', '') end::numeric
  from (select nullif(trim(replace(p, 'DKK', '')), '') as s) x
$$;

-- is_autorenew: 16 spellings (true/True/TRUE/T/YES/yes/Y/1 and false/False/FALSE/F/NO/no/N/0)
create or replace function saas_silver.parse_bool(p text) returns boolean
language sql immutable set search_path = '' as $$
  select case upper(trim(p)) when 'TRUE' then true when 'T' then true when 'YES' then true when 'Y' then true when '1' then true
                             when 'FALSE' then false when 'F' then false when 'NO' then false when 'N' then false when '0' then false end
$$;

-- ---------- silver tables ----------
create table if not exists saas_silver.accounts (
    account_id      text primary key,
    account_name    text not null,
    segment         text not null,
    region          text not null,          -- CRM master (R2-3)
    region_billing  text,                   -- Billing value, kept for the conflict check
    region_conflict boolean not null,
    signup_date     date
);

create table if not exists saas_silver.plans (
    plan_id    text primary key,
    plan_name  text not null,
    plan_tier  text not null,
    list_price numeric(12,2)
);

create table if not exists saas_silver.plan_prices (
    plan_id    text not null,
    price      numeric(12,2) not null,
    valid_from date not null,
    valid_to   date,                         -- null = current price
    primary key (plan_id, valid_from)
);

create table if not exists saas_silver.regions (
    region_id   text primary key,
    region_name text not null,
    city        text not null,
    country     text not null
);

create table if not exists saas_silver.account_managers (
    account_id           text not null,
    account_manager_id   text not null,
    account_manager_name text not null,
    primary key (account_id, account_manager_id)
);

create table if not exists saas_silver.mrr_targets (
    region_id     text not null,
    month_start   date not null,
    target_amount numeric(14,2) not null,
    primary key (region_id, month_start)
);

create table if not exists saas_silver.invoices (
    source_line          int primary key,
    invoice_id           text not null unique,
    invoice_date         date,                 -- parsed; derived when missing/future (see invoice_date_derived)
    invoice_date_raw     text,
    invoice_date_format  text not null,
    invoice_date_status  text not null,        -- ok / missing / future
    invoice_date_derived boolean not null,
    account_id           text,
    plan_id              text,
    region_id            text,
    seats                int,
    seat_price           numeric(12,2),
    price_list_at_date   numeric(12,2),        -- hist_plan_prices on the invoice date
    expected_amount      numeric(14,2),        -- seats x seat_price
    amount               numeric(14,2),        -- parsed source value, unchanged
    amount_raw           text,
    amount_issue         text not null,        -- ok / missing / negative / zero on revenue status / spike (>5x expected) / mismatch
    status               text not null,
    is_autorenew         boolean,
    is_autorenew_raw     text
);

do $$
declare t text;
begin
  foreach t in array array['accounts','plans','plan_prices','regions','account_managers','mrr_targets','invoices'] loop
    execute format('alter table saas_silver.%I enable row level security', t);
  end loop;
end $$;

-- ---------- load procedure ----------
create or replace procedure saas_silver.load_silver()
language plpgsql
set search_path = ''
as $$
declare
    v_rows        bigint;
    v_extract_end date;
begin
    truncate saas_silver.accounts, saas_silver.plans, saas_silver.plan_prices,
             saas_silver.regions, saas_silver.account_managers,
             saas_silver.mrr_targets, saas_silver.invoices;

    -- Accounts: CRM (dim_accounts) is master for region; Billing only fills a missing value (R2-3)
    insert into saas_silver.accounts (account_id, account_name, segment, region, region_billing, region_conflict, signup_date)
    select trim(c.account_id),
           coalesce(trim(c.account_name), trim(b.account_name), 'n/a'),
           coalesce(trim(c.segment), 'n/a'),
           coalesce(trim(c.region), trim(b.region), 'n/a'),
           trim(b.region),
           coalesce(trim(c.region) <> trim(b.region), false),
           c.signup_date
    from saas_bronze.dim_accounts c
    left join saas_bronze.billing_accounts b on trim(b.account_id) = trim(c.account_id)
    where c.account_id is not null;

    insert into saas_silver.plans (plan_id, plan_name, plan_tier, list_price)
    select trim(plan_id), trim(plan_name), coalesce(trim(plan_tier), 'n/a'), list_price
    from saas_bronze.dim_plans;

    insert into saas_silver.plan_prices (plan_id, price, valid_from, valid_to)
    select trim(plan_id), price, valid_from, valid_to
    from saas_bronze.hist_plan_prices;

    insert into saas_silver.regions (region_id, region_name, city, country)
    select trim(region_id), trim(region_name), trim(city), trim(country)
    from saas_bronze.dim_regions;

    -- Bridge: 89 repeated (account, manager) pairs in the source -> one row per pair
    insert into saas_silver.account_managers (account_id, account_manager_id, account_manager_name)
    select trim(account_id), trim(account_manager_id), min(trim(account_manager_name))
    from saas_bronze.bridge_account_managers
    where account_id is not null and account_manager_id is not null
    group by 1, 2;

    -- Wide targets -> long; an empty cell means "no target", not 0
    insert into saas_silver.mrr_targets (region_id, month_start, target_amount)
    select trim(t.region_id), make_date(t.year, v.m, 1), v.val
    from saas_bronze.wide_mrr_targets t
    cross join lateral (values (1, t.jan), (2, t.feb), (3, t.mar), (4, t.apr), (5, t.may), (6, t.jun),
                               (7, t.jul), (8, t.aug), (9, t.sep), (10, t.oct), (11, t.nov), (12, t.dec)) v(m, val)
    where v.val is not null;

    -- Invoices step 1: parse
    -- Note: lineage parsers may stop at a temp table built with `on commit drop as`; trace amount by hand
    -- (silver.invoices.amount <- tmp_inv.amount <- bronze.fact_invoices.amount) or use a CTE instead.
    create temporary table tmp_inv on commit drop as
    select b.source_line,
           trim(b.invoice_id)                                   as invoice_id,
           saas_silver.parse_date(trim(b.invoice_date))   as parsed_date,
           b.invoice_date                                       as invoice_date_raw,
           saas_silver.date_format(trim(b.invoice_date))  as invoice_date_format,
           trim(b.account_id)                                   as account_id,
           trim(b.plan_id)                                      as plan_id,
           trim(b.region_id)                                    as region_id,
           b.seats,
           b.seat_price,
           round(b.seats * b.seat_price, 2)                     as expected_amount,
           saas_silver.parse_amount(b.amount)             as amount,
           b.amount                                             as amount_raw,
           trim(b.status)                                       as status,
           saas_silver.parse_bool(b.is_autorenew)         as is_autorenew,
           b.is_autorenew                                       as is_autorenew_raw
    from saas_bronze.fact_invoices b;

    -- Extract end = last date before the first gap of more than 7 days between consecutive invoice dates
    -- (the dense daily series ends 2026-09-05; 60 later dates up to 2029 are scattered single days)
    select coalesce((select min(g.prev_date) from (select d, lag(d) over (order by d) as prev_date
                                                    from (select distinct parsed_date as d from tmp_inv
                                                          where parsed_date is not null) x) g
                     where g.d - g.prev_date > 7),
                    (select max(parsed_date) from tmp_inv))
      into v_extract_end;
    raise notice 'silver.invoices: extract end %', v_extract_end;

    -- Invoices step 2: date status, derived dates (R2-2 B: invoice ids are in date order -> date of the
    -- previous valid invoice line, else the next one), point-in-time price, amount flags (R2-6 A)
    insert into saas_silver.invoices (source_line, invoice_id, invoice_date, invoice_date_raw, invoice_date_format,
        invoice_date_status, invoice_date_derived, account_id, plan_id, region_id, seats, seat_price, price_list_at_date,
        expected_amount, amount, amount_raw, amount_issue, status, is_autorenew, is_autorenew_raw)
    select s.source_line, s.invoice_id,
           case when s.date_status = 'ok' then s.parsed_date
                else coalesce(
                    (select p.parsed_date from tmp_inv p
                     where p.source_line < s.source_line and p.parsed_date <= v_extract_end
                     order by p.source_line desc limit 1),
                    (select n.parsed_date from tmp_inv n
                     where n.source_line > s.source_line and n.parsed_date <= v_extract_end
                     order by n.source_line limit 1)) end              as invoice_date,
           s.invoice_date_raw, s.invoice_date_format, s.date_status,
           s.date_status <> 'ok'                                       as invoice_date_derived,
           s.account_id, s.plan_id, s.region_id, s.seats, s.seat_price,
           null::numeric                                               as price_list_at_date,
           s.expected_amount, s.amount, s.amount_raw,
           case when s.amount is null                                              then 'missing'
                when s.amount < 0                                                  then 'negative'
                when s.amount = 0 and s.status in ('Paid', 'Invoiced')             then 'zero on revenue status'
                when s.expected_amount > 0 and s.amount > 5 * s.expected_amount    then 'spike (>5x expected)'
                when s.amount <> s.expected_amount                                 then 'mismatch'
                else 'ok' end                                          as amount_issue,
           s.status, s.is_autorenew, s.is_autorenew_raw
    from (select t.*,
                 case when t.parsed_date is null          then 'missing'
                      when t.parsed_date > v_extract_end  then 'future'
                      else 'ok' end as date_status
          from tmp_inv t) s;
    get diagnostics v_rows = row_count; raise notice 'silver.invoices: %', v_rows;

    -- Point-in-time list price on the (final) invoice date: the version valid on the date,
    -- else (date before every version) the first version
    update saas_silver.invoices i
    set price_list_at_date = (
        select h.price from saas_silver.plan_prices h
        where h.plan_id = i.plan_id
        order by (h.valid_from <= i.invoice_date and (h.valid_to is null or h.valid_to >= i.invoice_date)) desc,
                 h.valid_from
        limit 1);
exception
    when others then
        raise notice 'load_silver failed: %', sqlerrm;
        raise;
end;
$$;
