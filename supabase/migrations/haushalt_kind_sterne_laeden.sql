create table public.fd_chores (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.fd_families(id) on delete cascade,
  title text not null, stars smallint not null default 1 check (stars between 1 and 3),
  created_at timestamptz not null default now()
);
create index on public.fd_chores(family_id);
create table public.fd_rewards (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.fd_families(id) on delete cascade,
  title text not null, cost int not null check (cost between 1 and 999), kind text not null default 'one' check (kind in ('one','both')),
  created_at timestamptz not null default now()
);
create index on public.fd_rewards(family_id);
create table public.fd_vouchers (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.fd_families(id) on delete cascade,
  title text not null, cost int not null, who text not null check (who in ('a','b','both')),
  created_at timestamptz not null default now(), used_at timestamptz
);
create index on public.fd_vouchers(family_id);
create table public.fd_star_log (
  task_id uuid not null, who text not null check (who in ('a','b')),
  family_id uuid not null references public.fd_families(id) on delete cascade,
  stars int not null, at timestamptz not null default now(),
  primary key (task_id, who)
);
create index on public.fd_star_log(family_id);
alter table public.fd_chores enable row level security;
alter table public.fd_rewards enable row level security;
alter table public.fd_vouchers enable row level security;
alter table public.fd_star_log enable row level security;
revoke all on public.fd_chores, public.fd_rewards, public.fd_vouchers, public.fd_star_log from anon, authenticated;

alter table public.fd_families add column kid_name text not null default '';
alter table public.fd_shopping add column area text not null default '' check (area in ('','kid'));
alter table public.fd_shopping add column store text not null default '' check (store in ('','super','drug','diy','other'));
alter table public.fd_tasks add column area text not null default '' check (area in ('','kid'));
alter table public.fd_tasks add column stars smallint not null default 1 check (stars between 0 and 3);
alter table public.fd_tasks add column chore_id uuid references public.fd_chores(id) on delete set null;
alter table public.fd_tasks add column notified_to text not null default '';
create index on public.fd_tasks(chore_id) where chore_id is not null;

-- Sterne gehen an die zugeteilte Person, bei "beide" an beide, sonst an den, der abhakt.
create function public.fd_star_sync() returns trigger
language plpgsql security definer set search_path to '' as $$
declare w text;
begin
  if tg_op = 'UPDATE' and new.done = old.done and new.who = old.who and new.done_by = old.done_by and new.stars = old.stars then return null; end if;
  delete from public.fd_star_log where task_id = new.id;
  if new.done and new.stars > 0 then
    w := case when new.who <> '' then new.who else new.done_by end;
    insert into public.fd_star_log(task_id, who, family_id, stars)
    select new.id, x, new.family_id, new.stars from unnest(array['a','b']) x where w = x or w = 'both';
  end if;
  return null;
end $$;
create trigger fd_star_sync after insert or update on public.fd_tasks for each row execute function public.fd_star_sync();

create function public.fd_stars(p_family uuid) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_object_agg(x, coalesce((select sum(l.stars) from public.fd_star_log l where l.family_id = p_family and l.who = x), 0)
    - coalesce((select sum(v.cost) from public.fd_vouchers v where v.family_id = p_family and v.who in (x, 'both')), 0)) from unnest(array['a','b']) x
$$;

create function public.fd_chore_save(p_token text, p jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v uuid := public.fd_fid(p_token); r uuid; t text := btrim(coalesce(p->>'title', ''));
begin
  if t = '' then raise exception 'title_required'; end if;
  if length(t) > 140 then raise exception 'title_too_long'; end if;
  if nullif(p->>'id', '') is not null then
    update public.fd_chores set title = t, stars = coalesce((p->>'stars')::int, stars) where id = (p->>'id')::uuid and family_id = v returning id into r;
  else
    if (select count(*) from public.fd_chores where family_id = v) >= 100 then raise exception 'too_many'; end if;
    insert into public.fd_chores(family_id, title, stars) values (v, t, coalesce((p->>'stars')::int, 1)) returning id into r;
  end if;
  return r;
end $$;
create function public.fd_chore_delete(p_token text, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin delete from public.fd_chores where id = p_id and family_id = public.fd_fid(p_token); end $$;
-- Nehmen oder weitergeben (p_who a, b, both), abgeben (p_who leer)
create function public.fd_chore_take(p_token text, p_id uuid, p_who text, p_date date, p_by text) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v uuid := public.fd_fid(p_token); c public.fd_chores; r uuid;
begin
  if p_who is null or p_who not in ('', 'a', 'b', 'both') then raise exception 'bad_who'; end if;
  select * into c from public.fd_chores where id = p_id and family_id = v for update;
  if c.id is null then raise exception 'unknown_chore'; end if;
  select id into r from public.fd_tasks where chore_id = c.id and not done order by created_at desc limit 1;
  if p_who = '' then
    delete from public.fd_tasks where id = r; return null;
  elsif r is not null then
    update public.fd_tasks set who = p_who, date = greatest(date, p_date) where id = r;
  else
    insert into public.fd_tasks(family_id, title, who, date, stars, chore_id, created_by) values (v, c.title, p_who, p_date, c.stars, c.id, coalesce(p_by, '')) returning id into r;
  end if;
  return r;
end $$;
create function public.fd_reward_save(p_token text, p jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v uuid := public.fd_fid(p_token); r uuid; t text := btrim(coalesce(p->>'title', ''));
begin
  if t = '' then raise exception 'title_required'; end if;
  if length(t) > 140 then raise exception 'title_too_long'; end if;
  if nullif(p->>'id', '') is not null then
    update public.fd_rewards set title = t, cost = (p->>'cost')::int, kind = p->>'kind' where id = (p->>'id')::uuid and family_id = v returning id into r;
  else
    if (select count(*) from public.fd_rewards where family_id = v) >= 50 then raise exception 'too_many'; end if;
    insert into public.fd_rewards(family_id, title, cost, kind) values (v, t, (p->>'cost')::int, coalesce(p->>'kind', 'one')) returning id into r;
  end if;
  return r;
end $$;
create function public.fd_reward_delete(p_token text, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin delete from public.fd_rewards where id = p_id and family_id = public.fd_fid(p_token); end $$;
create function public.fd_reward_redeem(p_token text, p_id uuid, p_who text) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v uuid := public.fd_fid(p_token); w public.fd_rewards; s jsonb; r uuid; x text;
begin
  perform 1 from public.fd_families where id = v for update;
  select * into w from public.fd_rewards where id = p_id and family_id = v;
  if w.id is null then raise exception 'unknown_reward'; end if;
  x := case when w.kind = 'both' then 'both' else p_who end;
  if x is null or x not in ('a','b','both') or (w.kind = 'one' and x = 'both') then raise exception 'bad_who'; end if;
  s := public.fd_stars(v);
  if (x in ('a','both') and (s->>'a')::int < w.cost) or (x in ('b','both') and (s->>'b')::int < w.cost) then raise exception 'not_enough'; end if;
  insert into public.fd_vouchers(family_id, title, cost, who) values (v, w.title, w.cost, x) returning id into r;
  return r;
end $$;
create function public.fd_voucher_use(p_token text, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin update public.fd_vouchers set used_at = now() where id = p_id and used_at is null and family_id = public.fd_fid(p_token); end $$;

-- Nur Server: wer muss von einer Zuteilung erfahren? Jede Zuteilung wird nur einmal gemeldet.
create function public.fd_push_notice(p_token text, p_id uuid, p_by text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v uuid := public.fd_fid(p_token); t public.fd_tasks; f public.fd_families; b text := case when p_by in ('a','b') then p_by else '' end;
begin
  select * into t from public.fd_tasks where id = p_id and family_id = v for update;
  if t.id is null or t.done or t.skipped or t.notified_to = t.who then return null; end if;
  update public.fd_tasks set notified_to = t.who where id = t.id;
  if t.who = '' or t.who = b then return null; end if;
  select * into f from public.fd_families where id = v;
  return jsonb_build_object('title', t.title, 'time', t.time,
    'day', case t.date - (now() at time zone f.tz)::date when 0 then 'heute' when 1 then 'morgen' else to_char(t.date, 'DD.MM.') end,
    'by', case b when 'a' then f.members->0->>'name' when 'b' then f.members->1->>'name' else '' end, 'both', t.who = 'both',
    'subs', coalesce((select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)) from public.fd_push_subs s
      where s.family_id = v and s.who <> '' and s.who <> b and (t.who = 'both' or s.who = t.who)), '[]'::jsonb));
end $$;

revoke all on function public.fd_star_sync(), public.fd_stars(uuid), public.fd_push_notice(text,uuid,text) from public, anon, authenticated;
grant execute on function public.fd_push_notice(text,uuid,text) to service_role;
revoke all on function public.fd_chore_save(text,jsonb), public.fd_chore_delete(text,uuid), public.fd_chore_take(text,uuid,text,date,text), public.fd_reward_save(text,jsonb), public.fd_reward_delete(text,uuid), public.fd_reward_redeem(text,uuid,text), public.fd_voucher_use(text,uuid) from public;
grant execute on function public.fd_chore_save(text,jsonb), public.fd_chore_delete(text,uuid), public.fd_chore_take(text,uuid,text,date,text), public.fd_reward_save(text,jsonb), public.fd_reward_delete(text,uuid), public.fd_reward_redeem(text,uuid,text), public.fd_voucher_use(text,uuid) to anon, authenticated;

create or replace function public.fd_state(p_token text, p_today date) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v uuid := public.fd_fid(p_token); r jsonb;
begin
  select jsonb_build_object(
    'family', (select jsonb_build_object('name', f.name, 'members', f.members, 'planTime', f.plan_time, 'bannerV', f.banner_v, 'hasBanner', f.banner is not null, 'kid', f.kid_name) from public.fd_families f where f.id = v),
    'tasks', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'details', t.details, 'who', t.who, 'date', t.date, 'time', t.time, 'prio', t.prio, 'done', t.done, 'doneBy', t.done_by, 'routineId', t.routine_id, 'skipped', t.skipped, 'area', t.area, 'stars', t.stars, 'choreId', t.chore_id))
      from public.fd_tasks t where t.family_id = v and (t.date >= p_today - 1 or (not t.done and t.routine_id is null) or (t.date is null and t.done_at > now() - interval '1 day') or t.area = 'kid'
        or (t.date >= p_today - 36 and exists (select 1 from public.fd_routines m where m.id = t.routine_id and m.month_rule <> '')))), '[]'::jsonb),
    'routines', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'title', x.title, 'days', to_jsonb(x.days), 'who', x.who, 'time', x.time, 'active', x.active, 'month', x.month_rule, 'since', x.month_since)) from public.fd_routines x where x.family_id = v), '[]'::jsonb),
    'shop', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'title', s.title, 'done', s.done, 'area', s.area, 'store', s.store)) from public.fd_shopping s where s.family_id = v), '[]'::jsonb),
    'chores', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title, 'stars', c.stars, 'lastAt', l.done_at, 'lastBy', case when l.who <> '' then l.who else l.done_by end) order by c.created_at, c.id)
      from public.fd_chores c left join lateral (select k.done_at, k.who, k.done_by from public.fd_tasks k where k.chore_id = c.id and k.done order by k.done_at desc limit 1) l on true where c.family_id = v), '[]'::jsonb),
    'rewards', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'title', w.title, 'cost', w.cost, 'kind', w.kind) order by w.cost, w.created_at) from public.fd_rewards w where w.family_id = v), '[]'::jsonb),
    'vouchers', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'title', o.title, 'who', o.who) order by o.created_at) from public.fd_vouchers o where o.family_id = v and o.used_at is null), '[]'::jsonb),
    'stars', public.fd_stars(v),
    'events', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'date', e.date, 'title', e.title, 'time', e.time, 'allDay', e.all_day)) from public.fd_events e where e.family_id = v and e.date >= p_today and e.date < p_today + 60), '[]'::jsonb),
    'day', (select jsonb_build_object('plannedAt', d.planned_at, 'by', d.planned_by) from public.fd_days d where d.family_id = v and d.date = p_today)
  ) into r;
  return r;
end $$;

-- Bereich "kid" beim Anlegen einer Aufgabe; der Rest von fd_task_save bleibt unverändert.
create function public.fd_kid_task_add(p_token text, p jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare r uuid := public.fd_task_save(p_token, p - 'id' - 'routineId');
begin
  update public.fd_tasks set area = 'kid' where id = r;
  return r;
end $$;
revoke all on function public.fd_kid_task_add(text,jsonb) from public;
grant execute on function public.fd_kid_task_add(text,jsonb) to anon, authenticated;

create or replace function public.fd_shop_save(p_token text, p jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v uuid := public.fd_fid(p_token); sid uuid;
begin
  if length(coalesce(p->>'title', '')) > 120 then raise exception 'title_too_long'; end if;
  if nullif(p->>'id', '') is not null then
    update public.fd_shopping set title = coalesce(nullif(btrim(p->>'title'), ''), title), done = coalesce((p->>'done')::boolean, done), store = coalesce(p->>'store', store)
    where id = (p->>'id')::uuid and family_id = v returning id into sid;
  else
    if coalesce(btrim(p->>'title'), '') = '' then raise exception 'title_required'; end if;
    insert into public.fd_shopping(family_id, title, area, store) values (v, btrim(p->>'title'), coalesce(p->>'area', ''), coalesce(p->>'store', '')) returning id into sid;
  end if;
  return sid;
end $$;

create function public.fd_kid_name(p_token text, p_name text) returns void
language plpgsql security definer set search_path to '' as $$
begin update public.fd_families set kid_name = left(btrim(coalesce(p_name, '')), 30) where id = public.fd_fid(p_token); end $$;
revoke all on function public.fd_kid_name(text,text) from public;
grant execute on function public.fd_kid_name(text,text) to anon, authenticated;
