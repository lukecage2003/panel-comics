-- D-148 (migration 27) : « … griffonne » (quelqu'un écrit) et « Vu par » détaillé dans les groupes.
-- Additive : une table éphémère, une fonction ajoutée, api.thread_state complétée (mêmes entrées, champs en plus).
-- Aucune donnée existante n'est modifiée ; le contenu des messages reste chiffré et n'est jamais lu.

-- Qui écrit en ce moment : une ligne par personne et par fil, réécrite au plus toutes les 3 s, valable 8 s
create table messaging.typing (
  thread_id uuid not null,
  user_id   uuid not null references community.members (user_id) on delete cascade,
  at        timestamptz not null default now(),
  primary key (thread_id, user_id)
);
alter table messaging.typing enable row level security;
revoke all on messaging.typing from public, anon, authenticated;

create function api.typing_ping(p_thread uuid) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'forbidden' using errcode = '42501'; end if;
  if not exists (select 1 from messaging.conversations c where c.id = p_thread and me in (c.a, c.b))
     and not exists (select 1 from messaging.group_members g where g.group_id = p_thread and g.user_id = me and g.status = 'active') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  -- Réciproque, comme les accusés « Vu » : qui les coupe ne signale pas non plus qu'il écrit
  if not messaging.receipts_on(me) then return pg_catalog.jsonb_build_object('typing', false); end if;
  insert into messaging.typing (thread_id, user_id, at) values (p_thread, me, now())
    on conflict (thread_id, user_id) do update set at = now() where messaging.typing.at < now() - interval '2 seconds';
  delete from messaging.typing where at < now() - interval '10 minutes';
  return pg_catalog.jsonb_build_object('typing', true);
end $$;

-- État d'un fil : en plus de la migration 26, le pseudo et l'heure de lecture de chaque membre d'un groupe,
-- et les pseudos de ceux qui écrivent (seulement si l'on garde soi-même les accusés)
create or replace function api.thread_state(p_thread uuid) returns jsonb
language plpgsql security definer set search_path = '' stable
as $$
declare me uuid := auth.uid(); c messaging.conversations; mine boolean := messaging.receipts_on(auth.uid()); seen jsonb := null; gone jsonb; typing jsonb := '[]'::jsonb;
begin
  select * into c from messaging.conversations where id = p_thread and me in (a, b);
  if found then
    if mine and messaging.receipts_on(case when c.a = me then c.b else c.a end) then
      select pg_catalog.jsonb_build_object('upto', r.last_id, 'at', r.updated_at) into seen
        from messaging.reads r where r.thread_id = c.id and r.user_id = case when c.a = me then c.b else c.a end;
    end if;
  elsif exists (select 1 from messaging.group_members g where g.group_id = p_thread and g.user_id = me and g.status = 'active') then
    if mine then
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('upto', r.last_id, 'handle', m.handle::text, 'at', r.updated_at) order by r.last_id desc, r.updated_at) into seen
        from messaging.reads r join messaging.group_members g on g.group_id = p_thread and g.user_id = r.user_id and g.status = 'active'
        join community.members m on m.user_id = r.user_id
        where r.thread_id = p_thread and r.user_id <> me and messaging.receipts_on(r.user_id);
    end if;
  else raise exception 'not_found' using errcode = 'P0002'; end if;
  if mine then
    select coalesce(pg_catalog.jsonb_agg(m.handle::text order by m.handle), '[]'::jsonb) into typing
      from messaging.typing t join community.members m on m.user_id = t.user_id
      where t.thread_id = p_thread and t.user_id <> me and t.at > now() - interval '8 seconds' and messaging.receipts_on(t.user_id)
        and (c.id is not null or exists (select 1 from messaging.group_members g where g.group_id = p_thread and g.user_id = t.user_id and g.status = 'active'));
  end if;
  select coalesce(pg_catalog.jsonb_agg(u.message_id order by u.message_id), '[]'::jsonb) into gone
    from (select x.message_id from messaging.unsent x where x.thread_id = p_thread order by x.message_id desc limit 500) u;
  return pg_catalog.jsonb_build_object('receipts', mine, 'seen', seen, 'unsent', gone, 'typing', typing);
end $$;

revoke all on function api.typing_ping(uuid) from public, anon;
grant execute on function api.typing_ping(uuid) to authenticated;
