-- Push-Mitteilungen: einmal im SQL-Editor ausführen, nach schema.sql (mehrfach ausführen schadet nicht).
-- Alles hier ist nur für die Edge Function «einkauf-push» zugänglich, nicht von aussen.
create table if not exists public.einkauf_push_keys (id boolean primary key default true check (id), jwk jsonb not null);
create table if not exists public.einkauf_push_subs (
  list text not null, device text not null check (length(device) between 8 and 40),
  sub jsonb not null check (length(sub::text) <= 2000), updated_at timestamptz not null default now(),
  primary key (list, device));
create table if not exists public.einkauf_news (
  list text not null, item text not null check (length(item) <= 80), device text not null check (length(device) <= 40),
  at timestamptz not null default clock_timestamp(), primary key (list, item));
alter table public.einkauf_push_keys enable row level security;
alter table public.einkauf_push_subs enable row level security;
alter table public.einkauf_news enable row level security;
revoke all on public.einkauf_push_keys, public.einkauf_push_subs, public.einkauf_news from public, anon, authenticated;

create or replace function public.einkauf_hash(p_key text) returns text
language plpgsql immutable set search_path = '' as $$
begin
  if p_key is null or p_key !~ '^[a-z0-9]{32}$' then raise exception 'ungueltiger Schluessel'; end if;
  return encode(sha256(convert_to(p_key, 'UTF8')), 'hex');
end $$;

-- Schlüsselpaar der App: das erste gewinnt und bleibt
create or replace function public.einkauf_push_key(p_new jsonb default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if p_new is not null then insert into public.einkauf_push_keys (jwk) values (p_new) on conflict do nothing; end if;
  return (select jwk from public.einkauf_push_keys);
end $$;

create or replace function public.einkauf_push_sub(p_key text, p_device text, p_sub jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare h text := public.einkauf_hash(p_key);
begin
  delete from public.einkauf_push_subs where (list = h and device = p_device) or sub->>'endpoint' = p_sub->>'endpoint';
  if p_sub is null then return; end if;
  if (select count(*) from public.einkauf_push_subs where list = h) >= 10
     or (select count(*) from public.einkauf_push_subs) >= 100 then raise exception 'zu viele Geraete'; end if;
  insert into public.einkauf_push_subs (list, device, sub) values (h, p_device, p_sub);
end $$;

create or replace function public.einkauf_push_drop(p_endpoint text) returns void
language sql security definer set search_path = '' as $$
  delete from public.einkauf_push_subs where sub->>'endpoint' = p_endpoint
$$;

create or replace function public.einkauf_push_queue(p_key text, p_device text, p_ids text[]) returns void
language plpgsql security definer set search_path = '' as $$
declare h text := public.einkauf_hash(p_key);
begin
  insert into public.einkauf_news (list, item, device)
    select h, d.id, p_device from public.einkauf_docs d where d.list = h and d.c = 'items' and d.id = any (p_ids[1:200])
    on conflict (list, item) do update set device = excluded.device, at = clock_timestamp();
end $$;

-- Holt gesammelte Neuigkeiten ab, aber erst wenn 12 Sekunden Ruhe war: so gibt es eine Mitteilung statt vieler
create or replace function public.einkauf_push_take(p_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare h text := public.einkauf_hash(p_key); r jsonb;
begin
  perform pg_advisory_xact_lock(hashtext(h));
  if (select max(at) from public.einkauf_news where list = h) > clock_timestamp() - interval '12 seconds' then return '[]'::jsonb; end if;
  with n as (delete from public.einkauf_news where list = h returning item, device, at)
  select coalesce(jsonb_agg(jsonb_build_object('sub', s.sub, 'names', x.names)), '[]'::jsonb) into r
  from public.einkauf_push_subs s cross join lateral (
    select jsonb_agg((d.v->>'name') || case when coalesce(d.v->>'qty', '') <> '' then ' (' || (d.v->>'qty') || ')' else '' end order by n.at, d.v->>'t') as names
    from n join public.einkauf_docs d on d.list = h and d.c = 'items' and d.id = n.item
    where n.device <> s.device and not coalesce((d.v->>'done')::boolean, false)) x
  where s.list = h and x.names is not null;
  return r;
end $$;

revoke all on function public.einkauf_hash(text), public.einkauf_push_key(jsonb), public.einkauf_push_sub(text, text, jsonb),
  public.einkauf_push_drop(text), public.einkauf_push_queue(text, text, text[]), public.einkauf_push_take(text) from public, anon, authenticated;
grant execute on function public.einkauf_push_key(jsonb), public.einkauf_push_sub(text, text, jsonb),
  public.einkauf_push_drop(text), public.einkauf_push_queue(text, text, text[]), public.einkauf_push_take(text) to service_role;
