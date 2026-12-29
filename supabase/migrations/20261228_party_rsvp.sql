-- End-of-year party: RSVP by the deadline; venue is shown only to people who RSVP yes
alter table public.settings
  add column if not exists party_title text not null default 'End of Year Party',
  add column if not exists party_date date,
  add column if not exists party_time text not null default '',
  add column if not exists party_venue text not null default '',
  add column if not exists party_address text not null default '',
  add column if not exists party_map_url text not null default '',
  add column if not exists party_notes text not null default '',
  add column if not exists rsvp_deadline timestamptz not null default '2026-12-31 23:59:59+01';

-- party Sat 2 Jan 2027; RSVPs close end of Thu 31 Dec (Lagos time); venue to be announced
update public.settings set party_date = '2027-01-02', rsvp_deadline = '2026-12-31 23:59:59+01' where id = 1;

create table if not exists public.rsvps (
  participant_id uuid primary key references public.participants(id) on delete cascade,
  email text not null,
  attending boolean not null,
  note text not null default '',
  updated_at timestamptz not null default now()
);
alter table public.rsvps enable row level security;
revoke all on public.rsvps from anon, authenticated;

create or replace function public._party_json(p_show_venue boolean) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'title', s.party_title, 'date', s.party_date, 'time', s.party_time, 'notes', s.party_notes,
    'deadline', s.rsvp_deadline, 'open', now() <= s.rsvp_deadline,
    'going', (select count(*) from public.rsvps where attending),
    'venue', case when p_show_venue then s.party_venue end,
    'address', case when p_show_venue then s.party_address end,
    'map_url', case when p_show_venue then s.party_map_url end
  ) from public.settings s where s.id = 1
$$;

create or replace function public._rsvp_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('name', p.name, 'branch', p.branch, 'attending', r.attending, 'note', r.note,
    'party', public._party_json(r.attending))
  from public.rsvps r join public.participants p on p.id = r.participant_id where r.participant_id = p_id
$$;

create or replace function public.ss_party() returns jsonb
language sql stable security definer set search_path = '' as $$ select public._party_json(false) $$;

create or replace function public.ss_rsvp(p_branch text, p_name text, p_email text, p_attending boolean, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me public.participants; prev public.rsvps; em text := lower(trim(p_email));
begin
  if now() > (select rsvp_deadline from public.settings where id = 1) then
    raise exception 'RSVPs have closed. Speak to the organiser.';
  end if;
  if em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email address.'; end if;
  select * into me from public.participants where branch = p_branch and name = p_name;
  if not found then raise exception 'That name is not on the % list. Ask the organiser to add you.', p_branch; end if;
  if me.email is not null and me.email <> em then
    raise exception 'Use the same email you used for Secret Santa.';
  end if;
  select * into prev from public.rsvps where participant_id = me.id;
  if found and prev.email <> em then
    raise exception '% has already RSVPed with a different email.', p_name;
  end if;
  if exists (select 1 from public.rsvps where email = em and participant_id <> me.id) then
    raise exception 'That email has already been used to RSVP for someone else.';
  end if;
  insert into public.rsvps (participant_id, email, attending, note, updated_at)
  values (me.id, em, p_attending, left(coalesce(trim(p_note), ''), 300), now())
  on conflict (participant_id) do update set attending = excluded.attending, note = excluded.note, updated_at = now();
  if p_attending and (prev.participant_id is null or not prev.attending) then
    perform public._notify('rsvp', me.id);
  end if;
  return public._rsvp_json(me.id);
end $$;

create or replace function public.ss_rsvp_lookup(p_email text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare pid uuid;
begin
  select participant_id into pid from public.rsvps where email = lower(trim(p_email));
  if pid is null then raise exception 'No RSVP found for that email yet.'; end if;
  return public._rsvp_json(pid);
end $$;

create or replace function public.ss_admin_party(p_code text, p_title text, p_date date, p_time text, p_venue text,
  p_address text, p_map_url text, p_notes text, p_deadline timestamptz) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare before public.settings; after public.settings;
begin
  perform public._admin(p_code);
  select * into before from public.settings where id = 1;
  update public.settings set
    party_title = coalesce(nullif(trim(p_title), ''), party_title), party_date = p_date,
    party_time = coalesce(trim(p_time), ''), party_venue = coalesce(trim(p_venue), ''),
    party_address = coalesce(trim(p_address), ''), party_map_url = coalesce(trim(p_map_url), ''),
    party_notes = coalesce(trim(p_notes), ''), rsvp_deadline = coalesce(p_deadline, rsvp_deadline)
  where id = 1 returning * into after;
  -- venue announced or changed: email everyone who said yes
  if after.party_venue <> '' and (after.party_venue, after.party_address, after.party_map_url)
     is distinct from (before.party_venue, before.party_address, before.party_map_url) then
    perform public._notify('venue', null);
  end if;
  return public.ss_admin_rsvps(p_code);
end $$;

create or replace function public.ss_admin_rsvps(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public._admin(p_code);
  return jsonb_build_object(
    'party', public._party_json(true),
    'going', (select count(*) from public.rsvps where attending),
    'not_going', (select count(*) from public.rsvps where not attending),
    'no_reply', (select count(*) from public.participants p where not exists (select 1 from public.rsvps r where r.participant_id = p.id)),
    'branches', (select coalesce(jsonb_agg(jsonb_build_object('name', b.name,
        'people', (select coalesce(jsonb_agg(jsonb_build_object('name', p.name, 'email', r.email,
            'attending', r.attending, 'note', r.note) order by p.name), '[]')
          from public.participants p left join public.rsvps r on r.participant_id = p.id where p.branch = b.name))
        order by b.sort, b.name), '[]') from public.branches b)
  );
end $$;

revoke execute on function public._party_json(boolean), public._rsvp_json(uuid) from public, anon, authenticated;
grant execute on function public.ss_party(), public.ss_rsvp(text,text,text,boolean,text), public.ss_rsvp_lookup(text),
  public.ss_admin_party(text,text,date,text,text,text,text,text,timestamptz), public.ss_admin_rsvps(text) to anon, authenticated;
notify pgrst, 'reload schema';
