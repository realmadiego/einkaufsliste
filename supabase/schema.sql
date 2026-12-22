-- Einkaufsliste: einmal im SQL-Editor von Supabase ausführen (mehrfach ausführen schadet nicht).
-- Die Tabelle ist von aussen gesperrt. Zugriff geht nur über die zwei Funktionen
-- und nur mit dem geheimen Listenschlüssel aus dem Link. Gespeichert wird nur dessen Hash.
create table if not exists public.einkauf_docs (
  list text not null,
  c text not null check (c in ('items','history')),
  id text not null check (length(id) between 1 and 80),
  v jsonb not null check (jsonb_typeof(v) = 'object' and length(v::text) <= 1000),
  updated_at timestamptz not null default now(),
  primary key (list, c, id)
);
alter table public.einkauf_docs enable row level security;
revoke all on public.einkauf_docs from public, anon, authenticated;

create or replace function public.einkauf_pull(p_key text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('c', d.c, 'id', d.id, 'v', d.v)), '[]'::jsonb)
  from public.einkauf_docs d
  where d.list = encode(sha256(convert_to(p_key, 'UTF8')), 'hex')
$$;

create or replace function public.einkauf_push(p_key text, p_docs jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare h text := encode(sha256(convert_to(p_key, 'UTF8')), 'hex');
begin
  if p_key is null or p_key !~ '^[a-z0-9]{32}$' then raise exception 'ungueltiger Schluessel'; end if;
  if p_docs is null or jsonb_typeof(p_docs) <> 'array' or jsonb_array_length(p_docs) > 200 then raise exception 'ungueltige Daten'; end if;
  -- Obergrenzen, damit niemand die Datenbank füllen kann
  if not exists (select 1 from public.einkauf_docs where list = h)
     and (select count(distinct list) from public.einkauf_docs) >= 20 then raise exception 'zu viele Listen'; end if;
  delete from public.einkauf_docs d using jsonb_array_elements(p_docs) e
    where d.list = h and d.c = e->>'c' and d.id = e->>'id' and coalesce(jsonb_typeof(e->'v'), 'null') = 'null';
  insert into public.einkauf_docs (list, c, id, v)
    select h, e->>'c', e->>'id', e->'v' from jsonb_array_elements(p_docs) e where jsonb_typeof(e->'v') <> 'null'
    on conflict (list, c, id) do update set v = excluded.v, updated_at = now();
  if (select count(*) from public.einkauf_docs where list = h) > 3000 then raise exception 'Liste ist voll'; end if;
end $$;

revoke all on function public.einkauf_pull(text), public.einkauf_push(text, jsonb) from public;
grant execute on function public.einkauf_pull(text), public.einkauf_push(text, jsonb) to anon, authenticated;
