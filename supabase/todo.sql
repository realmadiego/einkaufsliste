-- To-do-Seiten: einmal im SQL-Editor ausführen, nach schema.sql und push.sql (mehrfach ausführen schadet nicht).
-- Bringt Mitteilungen pro Seite und Erinnerungen zu einem bestimmten Zeitpunkt.
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;

-- Welche Seiten ein Gerät hören will. Bisherige Geräte bleiben beim Einkauf.
alter table public.einkauf_push_subs add column if not exists pages text[] not null default '{einkauf}';

-- Schon verschickte Erinnerungen. Neuer Zeitpunkt = neue Erinnerung.
create table if not exists public.einkauf_reminded (
  list text not null, item text not null, at bigint not null, primary key (list, item, at));
alter table public.einkauf_reminded enable row level security;
revoke all on public.einkauf_reminded from public, anon, authenticated;

drop function if exists public.einkauf_push_sub(text, text, jsonb);
create or replace function public.einkauf_push_sub(p_key text, p_device text, p_sub jsonb, p_pages text[] default null) returns void
language plpgsql security definer set search_path = '' as $$
declare h text := public.einkauf_hash(p_key);
begin
  delete from public.einkauf_push_subs where (list = h and device = p_device) or sub->>'endpoint' = p_sub->>'endpoint';
  if p_sub is null then return; end if;
  if (select count(*) from public.einkauf_push_subs where list = h) >= 10
     or (select count(*) from public.einkauf_push_subs) >= 100 then raise exception 'zu viele Geraete'; end if;
  insert into public.einkauf_push_subs (list, device, sub, pages) values (h, p_device, p_sub,
    coalesce((select array_agg(p) from unnest(p_pages) p where p in ('einkauf', 'diego', 'laura')), '{einkauf}'));
end $$;

create or replace function public.einkauf_push_take(p_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare h text := public.einkauf_hash(p_key); r jsonb;
begin
  perform pg_advisory_xact_lock(hashtext(h));
  if (select max(at) from public.einkauf_news where list = h) > clock_timestamp() - interval '12 seconds' then return '[]'::jsonb; end if;
  with n as (delete from public.einkauf_news where list = h returning item, device, at)
  select coalesce(jsonb_agg(jsonb_build_object('sub', s.sub, 'page', x.page, 'names', x.names)), '[]'::jsonb) into r
  from public.einkauf_push_subs s cross join lateral (
    select coalesce(d.v->>'p', 'einkauf') as page,
      jsonb_agg((d.v->>'name') || case when coalesce(d.v->>'qty', '') <> '' then ' (' || (d.v->>'qty') || ')' else '' end order by n.at, d.v->>'t') as names
    from n join public.einkauf_docs d on d.list = h and d.c = 'items' and d.id = n.item
    where n.device <> s.device and d.v->>'done' is distinct from 'true' and coalesce(d.v->>'p', 'einkauf') = any (s.pages)
    group by 1) x
  where s.list = h;
  return r;
end $$;

-- Fällige, noch nicht verschickte Erinnerungen der letzten 24 Stunden
create or replace view public.einkauf_due with (security_invoker = true) as
  select * from (
    select d.list, d.id as item, d.v,
      case when d.v->>'at' ~ '^[0-9]{13}$' then (d.v->>'at')::bigint end as at
    from public.einkauf_docs d where d.c = 'items' and d.v->>'done' is distinct from 'true') x
  where x.at <= extract(epoch from now()) * 1000 and x.at > extract(epoch from now()) * 1000 - 86400000
    and not exists (select 1 from public.einkauf_reminded r where r.list = x.list and r.item = x.item and r.at = x.at);
revoke all on public.einkauf_due from public, anon, authenticated;

create or replace function public.einkauf_push_due() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb;
begin
  perform pg_advisory_xact_lock(hashtext('einkauf_due'));
  select coalesce(jsonb_agg(jsonb_build_object('sub', s.sub, 'page', coalesce(d.v->>'p', 'einkauf'), 'name', d.v->>'name', 'note', d.v->>'note')), '[]'::jsonb) into r
    from public.einkauf_due d join public.einkauf_push_subs s on s.list = d.list and coalesce(d.v->>'p', 'einkauf') = any (s.pages);
  insert into public.einkauf_reminded (list, item, at) select list, item, at from public.einkauf_due on conflict do nothing;
  delete from public.einkauf_reminded where at < extract(epoch from now()) * 1000 - 172800000;
  return r;
end $$;

create or replace function public.einkauf_push_version() returns int language sql immutable set search_path = '' as 'select 2';

revoke all on function public.einkauf_push_sub(text, text, jsonb, text[]), public.einkauf_push_take(text),
  public.einkauf_push_due(), public.einkauf_push_version() from public, anon, authenticated;
grant execute on function public.einkauf_push_sub(text, text, jsonb, text[]), public.einkauf_push_take(text),
  public.einkauf_push_due(), public.einkauf_push_version() to service_role;

-- Jede Minute nachsehen. Die Funktion wird nur aufgerufen, wenn wirklich etwas fällig ist.
select cron.schedule('einkauf-erinnerungen', '* * * * *', $$
  select net.http_post(url := 'https://mwcaxvwvtuelutwlwkgf.supabase.co/functions/v1/einkauf-push', body := '{"action":"due"}'::jsonb)
  where exists (select 1 from public.einkauf_due)
$$);
select cron.schedule('einkauf-aufraeumen', '17 3 * * *', $$
  delete from cron.job_run_details where end_time < now() - interval '3 days'
    and jobid in (select jobid from cron.job where jobname like 'einkauf-%')
$$);
