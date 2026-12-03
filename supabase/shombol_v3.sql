-- =====================================================================
-- SHOMBOL (সম্বল) v3 - Supabase Auth edition
--   * login = mobile number + password, using Supabase's own Auth (no SMS, no OTP cost)
--   * exactly ONE active device per account (enforced here, in the database)
--   * 14-day trial (server time, cannot be restarted), plans 3 / 6 / 12 months
--   * payment history + audit log, daily trial reminder data, account deletion
--   * cloud backup for trial AND paid users; data is never deleted automatically
--
-- ONLY ADDS new tables/functions. Old tables (subscriptions, device_logins, login_events,
-- cloud_backups) are NOT changed or dropped, so rollback = keep using the old app.
--
-- BEFORE RUNNING (once)
--   1. Table Editor -> subscriptions -> Export CSV  (backup of all current users and payments).
--   2. Best: run this first in a SECOND free Supabase project and test the app there.
--   3. Authentication -> Providers -> Email:  Enable = ON,  "Confirm email" = OFF,  Minimum password length = 8.
--      Authentication -> Providers -> Phone:  leave OFF (an SMS provider would cost money).
--      Authentication -> Rate Limits: keep sign-in / sign-up limits ON (lower them if you like).
-- =====================================================================
create extension if not exists pgcrypto;

-- ---------- 1. configuration + plans ----------
create table if not exists public.app_config (key text primary key, value text not null);
insert into public.app_config(key, value) values
  ('pepper', encode(gen_random_bytes(16), 'hex')),
  ('auth_domain', 'phone.shombol.app'),          -- login e-mail is 8801XXXXXXXXX@<this domain>; no mail is ever sent
  ('retention_days', '365')                      -- cloud data is kept this long after a plan ends (no automatic deletion)
on conflict (key) do nothing;

create table if not exists public.plans (
  code text primary key, title text not null, days int not null check (days > 0),
  price_bdt int not null check (price_bdt >= 0), is_trial boolean not null default false, sort int not null default 0
);
insert into public.plans(code, title, days, price_bdt, is_trial, sort) values
  ('trial', 'Free Trial', 14,   0, true, 0),
  ('m3',    '3 Months',   90, 499, false, 1),
  ('m6',    '6 Months',  180, 799, false, 2),
  ('y1',    '1 Year',    365, 1899, false, 3)
on conflict (code) do update set title = excluded.title, days = excluded.days, price_bdt = excluded.price_bdt, is_trial = excluded.is_trial, sort = excluded.sort;

-- ---------- 2. types (dropdowns in the Table Editor) ----------
do $$ begin create type public.acct_status as enum ('active','suspended','deleted'); exception when duplicate_object then null; end $$;
do $$ begin create type public.sub_state   as enum ('trial','active','expired');     exception when duplicate_object then null; end $$;
do $$ begin create type public.pay_status  as enum ('pending','approved','rejected'); exception when duplicate_object then null; end $$;

-- ---------- 3. tables ----------
create table if not exists public.accounts (
  id uuid primary key references auth.users(id) on delete cascade,
  phone text not null unique check (phone ~ '^01[3-9][0-9]{8}$'),
  status public.acct_status not null default 'active',     -- 'suspended' blocks the account
  active_session uuid,                                      -- the ONLY Supabase session allowed to use the account
  session_model text, session_ip text,
  business_name text, business_phone text, business_address text, business_logo text,
  legacy boolean not null default false,
  created_at timestamptz not null default now(),
  last_login_at timestamptz
);
create table if not exists public.account_log (            -- security / audit log (login, takeover, deletion...)
  id bigserial primary key, account_id uuid, event text not null, ip text, model text, details jsonb, at timestamptz not null default now()
);
create table if not exists public.claim_failures (id bigserial primary key, phone text, ip text, at timestamptz not null default now());
create index if not exists claim_failures_phone on public.claim_failures(phone, at);
create table if not exists public.legacy_claims (phone text primary key, account_id uuid, legacy_plan text, legacy_expires timestamptz, claimed_at timestamptz not null default now());
create table if not exists public.trial_registry (          -- survives account deletion: a trial can never restart
  phone_hash text primary key, started_at timestamptz not null default now(), source text not null default 'trial'
);
create table if not exists public.account_subscriptions (
  account_id uuid primary key references public.accounts(id) on delete cascade,
  plan_code text not null references public.plans(code),
  status public.sub_state not null,
  started_at timestamptz not null, expires_at timestamptz not null,
  last_reminder_on date, updated_at timestamptz not null default now()
);
create table if not exists public.subscription_events (
  id bigserial primary key, account_id uuid references public.accounts(id) on delete cascade,
  kind text not null, plan_code text, valid_from timestamptz, valid_to timestamptz, note text, created_at timestamptz not null default now()
);
create table if not exists public.payment_requests (
  id uuid primary key default gen_random_uuid(),
  account_id uuid references public.accounts(id) on delete set null,
  plan_code text not null references public.plans(code),
  amount_bdt int not null, amount_sent numeric(10,2),
  method text not null check (method in ('bkash','nagad')),
  sender_phone text, trx_id text not null,
  status public.pay_status not null default 'pending',
  submitted_at timestamptz not null default now(), reviewed_at timestamptz, reviewed_by text, admin_note text
);
create unique index if not exists payment_trx_unique on public.payment_requests (upper(trx_id)) where status <> 'rejected';
create index if not exists payment_account on public.payment_requests(account_id, submitted_at desc);
create table if not exists public.payment_audit (
  id bigserial primary key, request_id uuid, account_id uuid, action text not null, actor text, details jsonb, at timestamptz not null default now()
);
create table if not exists public.account_backups (
  account_id uuid primary key references public.accounts(id) on delete cascade,
  data jsonb not null, bytes int not null default 0, updated_at timestamptz not null default now()
);

-- ---------- 4. lock the tables: only the functions below can touch them ----------
alter table public.app_config enable row level security;       alter table public.plans enable row level security;
alter table public.accounts enable row level security;         alter table public.account_log enable row level security;
alter table public.claim_failures enable row level security;   alter table public.legacy_claims enable row level security;
alter table public.trial_registry enable row level security;   alter table public.account_subscriptions enable row level security;
alter table public.subscription_events enable row level security; alter table public.payment_requests enable row level security;
alter table public.payment_audit enable row level security;    alter table public.account_backups enable row level security;
revoke all on public.app_config, public.plans, public.accounts, public.account_log, public.claim_failures, public.legacy_claims,
  public.trial_registry, public.account_subscriptions, public.subscription_events, public.payment_requests, public.payment_audit,
  public.account_backups from anon, authenticated;
revoke all on sequence public.account_log_id_seq, public.claim_failures_id_seq, public.subscription_events_id_seq, public.payment_audit_id_seq from anon, authenticated;

-- ---------- 5. helpers (not callable from the app) ----------
create or replace function public.client_ip() returns text language sql stable as $$
  select coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip',
    split_part(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-forwarded-for', ''), ',', 1), '')
$$;
create or replace function public._sm_phone_hash(p text) returns text language sql stable security definer set search_path = public, extensions as $$
  select encode(digest(p || (select value from public.app_config where key = 'pepper'), 'sha256'), 'hex') $$;
create or replace function public._sm_sid() returns uuid language sql stable as $$ select nullif(auth.jwt() ->> 'session_id', '')::uuid $$;
-- the phone number comes from the signed token (e-mail local part), never from what the app sends
create or replace function public._sm_phone_from_jwt() returns text language sql stable security definer set search_path = public as $$
  select case when split_part(e, '@', 1) ~ '^8801[3-9][0-9]{8}$' and split_part(e, '@', 2) = (select value from public.app_config where key = 'auth_domain')
              then '0' || substring(split_part(e, '@', 1) from 4) end
    from (select lower(coalesce(auth.jwt() ->> 'email', '')) as e) q $$;
-- account id if (and only if) the caller is signed in AND this Supabase session is the account's one active session
create or replace function public._sm_acct() returns uuid language plpgsql stable security definer set search_path = public as $$
declare a public.accounts; sid uuid := public._sm_sid();
begin
  if auth.uid() is null or sid is null then return null; end if;
  select * into a from public.accounts where id = auth.uid();
  if not found or a.status <> 'active' or a.active_session is distinct from sid then return null; end if;
  return a.id;
end $$;
create or replace function public._sm_profile(p_acct uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('name', business_name, 'phone', business_phone, 'address', business_address, 'logo', business_logo) from public.accounts where id = p_acct $$;
create or replace function public._sm_status(p_acct uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.account_subscriptions; eff text; dnum int; pay public.payment_requests; bk timestamptz;
begin
  select * into s from public.account_subscriptions where account_id = p_acct;
  select * into pay from public.payment_requests where account_id = p_acct order by submitted_at desc limit 1;
  select updated_at into bk from public.account_backups where account_id = p_acct;
  if s.account_id is null then
    return jsonb_build_object('server_now', (extract(epoch from now()) * 1000)::bigint, 'sub', jsonb_build_object('status', 'none'), 'reminder_due', false, 'payment', null, 'backup_at', null);
  end if;
  eff := case when s.expires_at <= now() then 'expired' else s.status::text end;
  if eff = 'expired' and s.status::text <> 'expired' then
    update public.account_subscriptions set status = 'expired', updated_at = now() where account_id = p_acct;
    insert into public.subscription_events(account_id, kind, plan_code, valid_from, valid_to) values (p_acct, 'expired', s.plan_code, s.started_at, s.expires_at);
  end if;
  dnum := floor(extract(epoch from (now() - s.started_at)) / 86400)::int + 1;
  return jsonb_build_object(
    'server_now', (extract(epoch from now()) * 1000)::bigint,
    'sub', jsonb_build_object('code', s.plan_code, 'status', eff, 'started_at', (extract(epoch from s.started_at) * 1000)::bigint,
        'expires_at', (extract(epoch from s.expires_at) * 1000)::bigint, 'trial_day', case when eff = 'trial' then dnum else null end),
    'reminder_due', (eff = 'trial' and dnum >= 10 and s.last_reminder_on is distinct from (now() at time zone 'Asia/Dhaka')::date),
    'payment', case when pay.id is null then null else jsonb_build_object('id', pay.id, 'status', pay.status, 'plan_code', pay.plan_code,
        'trx_id', pay.trx_id, 'admin_note', pay.admin_note, 'submitted_at', (extract(epoch from pay.submitted_at) * 1000)::bigint) end,
    'backup_at', case when bk is null then null else (extract(epoch from bk) * 1000)::bigint end);
end $$;

-- ---------- 6. payment approval trigger (admin only changes the status dropdown) ----------
create or replace function public.pay_on_update() returns trigger language plpgsql security definer set search_path = public as $$
declare p public.plans; s public.account_subscriptions; base timestamptz; keep_start timestamptz;
begin
  if old.status <> 'pending' and new.status is distinct from old.status then raise exception 'This payment was already reviewed and cannot be changed.'; end if;
  if old.status = 'pending' and new.status in ('approved', 'rejected') then
    new.reviewed_at := now(); new.reviewed_by := coalesce(nullif(new.reviewed_by, ''), 'admin (dashboard)');
    if new.status = 'approved' and new.account_id is not null then
      select * into p from public.plans where code = new.plan_code;
      select * into s from public.account_subscriptions where account_id = new.account_id;
      base := greatest(now(), case when s.account_id is not null and s.expires_at > now() then s.expires_at else now() end);
      keep_start := case when s.account_id is not null and s.status = 'active' and s.expires_at > now() then s.started_at else now() end;
      insert into public.account_subscriptions(account_id, plan_code, status, started_at, expires_at)
      values (new.account_id, new.plan_code, 'active', keep_start, base + make_interval(days => p.days))
      on conflict (account_id) do update set plan_code = excluded.plan_code, status = 'active', started_at = excluded.started_at, expires_at = excluded.expires_at, updated_at = now();
      insert into public.subscription_events(account_id, kind, plan_code, valid_from, valid_to, note)
      values (new.account_id, 'payment_approved', new.plan_code, base, base + make_interval(days => p.days), 'trx ' || new.trx_id);
    end if;
    insert into public.payment_audit(request_id, account_id, action, actor, details)
    values (new.id, new.account_id, new.status::text, new.reviewed_by, jsonb_build_object('plan', new.plan_code, 'amount_bdt', new.amount_bdt, 'amount_sent', new.amount_sent, 'trx', new.trx_id, 'note', new.admin_note));
  end if;
  return new;
end $$;
drop trigger if exists trg_pay_on_update on public.payment_requests;
create trigger trg_pay_on_update before update on public.payment_requests for each row execute function public.pay_on_update();

-- ---------- 7. app functions (callable only by signed-in users, except sm_plans) ----------
-- Call right after every sign-in / sign-up. Creates the account on first use (trial or migration),
-- and makes THIS session the only active one (the previous device is signed out).
create or replace function public.sm_bootstrap(p_old_pin text, p_model text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare uid uuid := auth.uid(); ph text := public._sm_phone_from_jwt(); sid uuid := public._sm_sid();
        a public.accounts; leg public.subscriptions; is_leg boolean := false; has_reg boolean; reg public.trial_registry;
        h text; tdays int; code text; took boolean := false; ppl text;
begin
  if uid is null or ph is null or sid is null then return jsonb_build_object('ok', false, 'error', 'not_allowed'); end if;
  select * into a from public.accounts where id = uid;
  if not found then
    if exists (select 1 from public.accounts where phone = ph) then return jsonb_build_object('ok', false, 'error', 'phone_taken'); end if;
    select * into leg from public.subscriptions where device_id = ph;          -- user of the old (PIN) version?
    if found and not exists (select 1 from public.legacy_claims where phone = ph) then
      is_leg := true;
      if (select count(*) from public.claim_failures where phone = ph and at > now() - interval '1 hour') >= 5 then
        return jsonb_build_object('ok', false, 'error', 'too_many');
      end if;
      if p_old_pin is null or leg.pin_hash is null or crypt(p_old_pin, leg.pin_hash) <> leg.pin_hash then
        if p_old_pin is not null then insert into public.claim_failures(phone, ip) values (ph, public.client_ip()); end if;
        return jsonb_build_object('ok', false, 'error', case when p_old_pin is null then 'legacy_pin_required' else 'invalid_credentials' end);
      end if;
    end if;
    insert into public.accounts(id, phone, legacy, business_name, business_phone, business_address, business_logo)
    values (uid, ph, is_leg, case when is_leg then leg.business_name end, case when is_leg then leg.business_phone end,
            case when is_leg then leg.business_address end, case when is_leg then leg.business_logo end);
    select days into tdays from public.plans where code = 'trial';
    h := public._sm_phone_hash(ph);
    select * into reg from public.trial_registry where phone_hash = h;  has_reg := found;
    if is_leg and leg.plan::text <> 'free' and leg.expires_at is not null and leg.expires_at > now() then
      code := case leg.plan::text when 'yearly' then 'y1' else 'm3' end;        -- running paid plan: expiry date is kept EXACTLY
      insert into public.trial_registry(phone_hash, started_at, source) values (h, now(), 'migration') on conflict (phone_hash) do nothing;
      insert into public.account_subscriptions(account_id, plan_code, status, started_at, expires_at) values (uid, code, 'active', now(), leg.expires_at);
      insert into public.subscription_events(account_id, kind, plan_code, valid_from, valid_to, note) values (uid, 'migrated_legacy', code, now(), leg.expires_at, 'paid plan carried over');
    elsif has_reg then                                                          -- trial already used by this number
      insert into public.account_subscriptions(account_id, plan_code, status, started_at, expires_at)
      values (uid, 'trial', (case when reg.started_at + make_interval(days => tdays) > now() then 'trial' else 'expired' end)::public.sub_state,
              reg.started_at, reg.started_at + make_interval(days => tdays));    -- the ORIGINAL trial clock continues; it never restarts
      insert into public.subscription_events(account_id, kind, plan_code, note) values (uid, 'trial_already_used', 'trial', 'trial cannot restart');
    else                                                                        -- new user, or one-time migration trial
      insert into public.trial_registry(phone_hash, started_at, source) values (h, now(), case when is_leg then 'migration' else 'trial' end);
      insert into public.account_subscriptions(account_id, plan_code, status, started_at, expires_at) values (uid, 'trial', 'trial', now(), now() + make_interval(days => tdays));
      insert into public.subscription_events(account_id, kind, plan_code, valid_from, valid_to, note)
      values (uid, case when is_leg then 'migration_trial' else 'trial_started' end, 'trial', now(), now() + make_interval(days => tdays), case when is_leg then 'one-time migration trial' end);
    end if;
    if is_leg then
      insert into public.legacy_claims(phone, account_id, legacy_plan, legacy_expires) values (ph, uid, leg.plan::text, leg.expires_at);
      if leg.status::text = 'pending' and leg.trx_id is not null then            -- a payment waiting in the old version is carried over for the admin
        ppl := case leg.requested_plan::text when 'yearly' then 'y1' else 'm3' end;
        begin
          insert into public.payment_requests(account_id, plan_code, amount_bdt, amount_sent, method, sender_phone, trx_id, admin_note)
          values (uid, ppl, (select price_bdt from public.plans where code = ppl), leg.amount, coalesce(nullif(lower(leg.payment_method), ''), 'bkash'), leg.sender_phone, upper(leg.trx_id), 'carried over from old version - amount may differ from the new price');
        exception when others then null;
        end;
      end if;
    end if;
    insert into public.account_log(account_id, event, ip, model) values (uid, case when is_leg then 'legacy_claimed' else 'account_created' end, public.client_ip(), left(p_model, 60));
    select * into a from public.accounts where id = uid;
  end if;
  if a.status <> 'active' then return jsonb_build_object('ok', false, 'error', case when a.status = 'suspended' then 'suspended' else 'not_allowed' end); end if;
  took := a.active_session is not null and a.active_session is distinct from sid;
  update public.accounts set active_session = sid, session_model = left(coalesce(p_model, ''), 60), session_ip = public.client_ip(), last_login_at = now() where id = uid;
  insert into public.account_log(account_id, event, ip, model) values (uid, case when took then 'session_takeover' else 'login' end, public.client_ip(), left(coalesce(p_model, ''), 60));
  return jsonb_build_object('ok', true, 'took_over', took, 'profile', public._sm_profile(uid), 'status', public._sm_status(uid));
end $$;

create or replace function public.sm_release_session() returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update public.accounts set active_session = null where id = auth.uid() and active_session = public._sm_sid();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.sm_status() returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public._sm_acct();
begin
  if aid is null then return jsonb_build_object('ok', false, 'error', 'session_invalid'); end if;
  return jsonb_build_object('ok', true) || public._sm_status(aid);
end $$;

create or replace function public.sm_reminder_shown() returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public._sm_acct();
begin
  if aid is null then return jsonb_build_object('ok', false, 'error', 'session_invalid'); end if;
  update public.account_subscriptions set last_reminder_on = (now() at time zone 'Asia/Dhaka')::date where account_id = aid;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.sm_plans() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', code, 'title', title, 'days', days, 'price', price_bdt, 'trial', is_trial) order by sort), '[]'::jsonb) from public.plans $$;

create or replace function public.sm_submit_payment(p_plan text, p_method text, p_sender text, p_trx text, p_amount numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare aid uuid := public._sm_acct(); pl public.plans; t text := upper(trim(coalesce(p_trx, ''))); pid uuid;
begin
  if aid is null then raise exception 'session_invalid'; end if;
  select * into pl from public.plans where code = p_plan and not is_trial;
  if not found then raise exception 'invalid_plan'; end if;
  if lower(coalesce(p_method, '')) not in ('bkash', 'nagad') then raise exception 'invalid_method'; end if;
  if coalesce(p_sender, '') !~ '^01[3-9][0-9]{8}$' then raise exception 'invalid_sender'; end if;
  if t !~ '^[A-Z0-9]{6,40}$' then raise exception 'invalid_trx'; end if;
  if exists (select 1 from public.payment_requests where account_id = aid and status = 'pending') then raise exception 'pending_exists'; end if;
  if exists (select 1 from public.payment_requests where upper(trx_id) = t and status <> 'rejected') then raise exception 'trx_used'; end if;
  insert into public.payment_requests(account_id, plan_code, amount_bdt, amount_sent, method, sender_phone, trx_id)
  values (aid, p_plan, pl.price_bdt, p_amount, lower(p_method), p_sender, t) returning id into pid;
  insert into public.payment_audit(request_id, account_id, action, actor, details)
  values (pid, aid, 'submitted', 'customer', jsonb_build_object('plan', p_plan, 'amount_bdt', pl.price_bdt, 'amount_sent', p_amount, 'trx', t, 'method', lower(p_method)));
  return jsonb_build_object('ok', true, 'id', pid);
end $$;

create or replace function public.sm_history() returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public._sm_acct();
begin
  if aid is null then return jsonb_build_object('ok', false, 'error', 'session_invalid'); end if;
  return jsonb_build_object('ok', true,
    'payments', coalesce((select jsonb_agg(x order by (x->>'at')::bigint desc) from (
        select jsonb_build_object('plan', plan_code, 'amount', amount_bdt, 'method', method, 'trx', trx_id, 'status', status,
               'at', (extract(epoch from submitted_at) * 1000)::bigint, 'note', admin_note) x
          from public.payment_requests where account_id = aid order by submitted_at desc limit 50) q), '[]'::jsonb),
    'events', coalesce((select jsonb_agg(x order by (x->>'at')::bigint desc) from (
        select jsonb_build_object('kind', kind, 'plan', plan_code, 'from', (extract(epoch from valid_from) * 1000)::bigint,
               'to', (extract(epoch from valid_to) * 1000)::bigint, 'at', (extract(epoch from created_at) * 1000)::bigint) x
          from public.subscription_events where account_id = aid order by created_at desc limit 50) q), '[]'::jsonb));
end $$;

create or replace function public.sm_save_profile(p_name text, p_bphone text, p_addr text, p_logo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare aid uuid := public._sm_acct();
begin
  if aid is null then return jsonb_build_object('ok', false, 'error', 'session_invalid'); end if;
  if length(coalesce(p_logo, '')) > 80000 then return jsonb_build_object('ok', false, 'error', 'logo_too_big'); end if;
  update public.accounts set business_name = left(p_name, 80), business_phone = left(p_bphone, 20), business_address = left(p_addr, 160), business_logo = nullif(p_logo, '') where id = aid;
  return jsonb_build_object('ok', true);
end $$;

-- Cloud backup: SAVING needs a running trial or paid plan. RESTORING always works, so nobody's data is held hostage.
-- The reply contains record counts so the app can verify the upload against the phone before trusting it.
create or replace function public.sm_cloud_save(p_data jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public._sm_acct(); s public.account_subscriptions; n int := length(p_data::text);
begin
  if aid is null then return jsonb_build_object('ok', false, 'error', 'session_invalid'); end if;
  select * into s from public.account_subscriptions where account_id = aid;
  if s.account_id is null or s.expires_at <= now() or s.status = 'expired' then return jsonb_build_object('ok', false, 'error', 'subscription_expired'); end if;
  if n > 6000000 then return jsonb_build_object('ok', false, 'error', 'too_big'); end if;
  insert into public.account_backups(account_id, data, bytes, updated_at) values (aid, p_data, n, now())
  on conflict (account_id) do update set data = excluded.data, bytes = excluded.bytes, updated_at = now();
  return jsonb_build_object('ok', true, 'bytes', n, 'counts', jsonb_build_object(
    'products', coalesce(jsonb_array_length(p_data #> '{data,products}'), 0), 'customers', coalesce(jsonb_array_length(p_data #> '{data,customers}'), 0),
    'invoices', coalesce(jsonb_array_length(p_data #> '{data,invoices}'), 0), 'txns', coalesce(jsonb_array_length(p_data #> '{data,txns}'), 0),
    'costs', coalesce(jsonb_array_length(p_data #> '{data,costs}'), 0)));
end $$;

create or replace function public.sm_cloud_load() returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public._sm_acct(); b public.account_backups;
begin
  if aid is null then return jsonb_build_object('ok', false, 'error', 'session_invalid'); end if;
  select * into b from public.account_backups where account_id = aid;
  if not found then return jsonb_build_object('ok', false, 'error', 'none'); end if;
  return jsonb_build_object('ok', true, 'data', b.data, 'updated_at', (extract(epoch from b.updated_at) * 1000)::bigint);
end $$;

-- Delete my account. Needs the password again. Removes login, account, subscription, cloud data and old-version rows.
-- Payment records stay for accounting without the phone number; the trial registry keeps only a hash (trial cannot restart).
create or replace function public.sm_delete_account(p_password text) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare aid uuid := public._sm_acct(); hsh text; ph text;
begin
  if aid is null then return jsonb_build_object('ok', false, 'error', 'session_invalid'); end if;
  select encrypted_password into hsh from auth.users where id = aid;
  if hsh is null or crypt(coalesce(p_password, ''), hsh) <> hsh then return jsonb_build_object('ok', false, 'error', 'invalid_credentials'); end if;
  select phone into ph from public.accounts where id = aid;
  insert into public.payment_audit(account_id, action, actor, details) values (aid, 'account_deleted', 'customer', '{}'::jsonb);
  update public.payment_requests set sender_phone = 'deleted' where account_id = aid;
  update public.account_log set ip = null, model = null where account_id = aid;
  delete from public.subscriptions where device_id = ph;      -- old-version rows (cascades device_logins / cloud_backups)
  delete from public.legacy_claims where phone = ph;
  delete from auth.users where id = aid;                      -- cascades accounts, subscription, events, backups
  return jsonb_build_object('ok', true);
end $$;

-- ---------- 8. permissions ----------
revoke all on function public.client_ip(), public._sm_phone_hash(text), public._sm_sid(), public._sm_phone_from_jwt(), public._sm_acct(),
  public._sm_profile(uuid), public._sm_status(uuid), public.pay_on_update() from public, anon, authenticated;
revoke all on function public.sm_bootstrap(text,text), public.sm_release_session(), public.sm_status(), public.sm_reminder_shown(), public.sm_plans(),
  public.sm_submit_payment(text,text,text,text,numeric), public.sm_history(), public.sm_save_profile(text,text,text,text),
  public.sm_cloud_save(jsonb), public.sm_cloud_load(), public.sm_delete_account(text) from public, anon;
grant execute on function public.sm_plans() to anon, authenticated;
grant execute on function public.sm_bootstrap(text,text), public.sm_release_session(), public.sm_status(), public.sm_reminder_shown(),
  public.sm_submit_payment(text,text,text,text,numeric), public.sm_history(), public.sm_save_profile(text,text,text,text),
  public.sm_cloud_save(jsonb), public.sm_cloud_load(), public.sm_delete_account(text) to authenticated;

-- =====================================================================
-- ADMIN GUIDE (Table Editor)
--  * Approve / reject a payment : payment_requests -> row with status pending -> status dropdown -> Save. The plan is extended automatically
--                                 (renewals add to the remaining time) and an audit row is written.
--  * Suspend an account         : accounts -> status dropdown = suspended -> Save.
--  * Change a plan price        : plans -> price_bdt. Old requests keep the price they were made at.
--  * Manual grant               : account_subscriptions -> plan_code, status = active, expires_at -> Save.
--  * Logs                       : account_log (logins, device takeovers + IP), subscription_events, payment_audit.
--  * Storage use                : select count(*) accounts, pg_size_pretty(sum(bytes)) from account_backups;
--  * Accounts past retention    : select a.phone, s.expires_at from accounts a join account_subscriptions s on s.account_id=a.id
--                                 where s.expires_at < now() - ((select value from app_config where key='retention_days') || ' days')::interval;
--                                 (nothing is deleted automatically - you decide)
--  * FORGOT PASSWORD (admin-assisted, free; check the person's identity first, e.g. by a call):
--      update auth.users set encrypted_password = crypt('TEMP-PASSWORD-123', gen_salt('bf'))
--       where email = '8801XXXXXXXXX@phone.shombol.app';        -- then tell the user to log in and change it
--    (Self-service recovery by SMS needs a paid SMS provider; it is NOT enabled.)
-- =====================================================================
