-- Example (SaaS invoices) – schemas and bronze layer
-- Source: <source folder>/*.csv (8 files, UTF-8, comma separated, header line, LF, no BOM)
-- Bronze = replayable copy of the source. Columns in CSV header order; mixed-format columns are text.
-- Load: psql \copy (as pipeline_loader) into a temp table -> insert into raw_lines; then call load_bronze().

create schema if not exists saas_bronze;
create schema if not exists saas_silver;
create schema if not exists saas_gold;

-- Raw CSV lines (line 1 = header)
create table if not exists saas_bronze.raw_lines (
    file_name text not null,
    line_no   int  not null,
    line      text not null,
    primary key (file_name, line_no)
);
alter table saas_bronze.raw_lines enable row level security;

-- Split one CSV line into fields (quoted fields may contain commas; files contain no tabs/backslashes – checked)
create or replace function saas_bronze.split_csv_line(p_line text)
returns text[] language sql immutable set search_path = '' as $$
  select array_agg(nullif(trim(both '"' from m[1]), '') order by ord)
  from regexp_matches(p_line || ',', '("[^"]*"|[^,]*),', 'g') with ordinality as r(m, ord)
$$;

-- fact_invoices: invoice_date 5 formats + empty, amount 12+ formats, is_autorenew 16 spellings -> text
create table if not exists saas_bronze.fact_invoices (
    source_line  int primary key,
    invoice_id   text,
    invoice_date text,
    account_id   text,
    plan_id      text,
    region_id    text,
    seats        integer,
    seat_price   numeric(12,2),
    amount       text,
    status       text,
    is_autorenew text
);
create table if not exists saas_bronze.dim_accounts (
    source_line  int primary key,
    account_id   text,
    account_name text,
    segment      text,
    region       text,
    signup_date  date
);
create table if not exists saas_bronze.billing_accounts (
    source_line  int primary key,
    account_id   text,
    account_name text,
    region       text
);
create table if not exists saas_bronze.dim_plans (
    source_line int primary key,
    plan_id     text,
    plan_name   text,
    plan_tier   text,
    list_price  numeric(12,2)
);
create table if not exists saas_bronze.hist_plan_prices (
    source_line int primary key,
    plan_id     text,
    price       numeric(12,2),
    valid_from  date,
    valid_to    date
);
create table if not exists saas_bronze.dim_regions (
    source_line int primary key,
    region_id   text,
    region_name text,
    city        text,
    country     text
);
create table if not exists saas_bronze.bridge_account_managers (
    source_line          int primary key,
    account_id           text,
    account_manager_id   text,
    account_manager_name text
);
create table if not exists saas_bronze.wide_mrr_targets (
    source_line int primary key,
    region_id   text,
    year        integer,
    jan integer, feb integer, mar integer, apr integer, may integer, jun integer,
    jul integer, aug integer, sep integer, oct integer, nov integer, dec integer
);

do $$
declare t text;
begin
  foreach t in array array['fact_invoices','dim_accounts','billing_accounts','dim_plans','hist_plan_prices',
                           'dim_regions','bridge_account_managers','wide_mrr_targets'] loop
    execute format('alter table saas_bronze.%I enable row level security', t);
  end loop;
end $$;

-- Split raw_lines into the per-file tables (replay without re-uploading: call saas_bronze.load_bronze();)
create or replace procedure saas_bronze.load_bronze()
language plpgsql set search_path = '' as $$
begin
  truncate saas_bronze.fact_invoices, saas_bronze.dim_accounts, saas_bronze.billing_accounts,
           saas_bronze.dim_plans, saas_bronze.hist_plan_prices, saas_bronze.dim_regions,
           saas_bronze.bridge_account_managers, saas_bronze.wide_mrr_targets;

  insert into saas_bronze.fact_invoices (source_line, invoice_id, invoice_date, account_id, plan_id, region_id,
                                               seats, seat_price, amount, status, is_autorenew)
  select line_no, f[1], f[2], f[3], f[4], f[5], f[6]::int, f[7]::numeric, f[8], f[9], f[10]
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'fact_invoices' and line_no > 1) s;

  insert into saas_bronze.dim_accounts (source_line, account_id, account_name, segment, region, signup_date)
  select line_no, f[1], f[2], f[3], f[4], f[5]::date
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'dim_accounts' and line_no > 1) s;

  insert into saas_bronze.billing_accounts (source_line, account_id, account_name, region)
  select line_no, f[1], f[2], f[3]
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'billing_accounts' and line_no > 1) s;

  insert into saas_bronze.dim_plans (source_line, plan_id, plan_name, plan_tier, list_price)
  select line_no, f[1], f[2], f[3], f[4]::numeric
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'dim_plans' and line_no > 1) s;

  insert into saas_bronze.hist_plan_prices (source_line, plan_id, price, valid_from, valid_to)
  select line_no, f[1], f[2]::numeric, f[3]::date, f[4]::date
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'hist_plan_prices' and line_no > 1) s;

  insert into saas_bronze.dim_regions (source_line, region_id, region_name, city, country)
  select line_no, f[1], f[2], f[3], f[4]
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'dim_regions' and line_no > 1) s;

  insert into saas_bronze.bridge_account_managers (source_line, account_id, account_manager_id, account_manager_name)
  select line_no, f[1], f[2], f[3]
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'bridge_account_managers' and line_no > 1) s;

  insert into saas_bronze.wide_mrr_targets (source_line, region_id, year, jan, feb, mar, apr, may, jun,
                                                  jul, aug, sep, oct, nov, dec)
  select line_no, f[1], f[2]::int, f[3]::int, f[4]::int, f[5]::int, f[6]::int, f[7]::int,
         f[8]::int, f[9]::int, f[10]::int, f[11]::int, f[12]::int, f[13]::int, f[14]::int
  from (select line_no, saas_bronze.split_csv_line(line) f from saas_bronze.raw_lines
        where file_name = 'wide_mrr_targets' and line_no > 1) s;
end $$;
