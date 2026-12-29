-- let the public page know whether the venue has been announced (without revealing it)
create or replace function public._party_json(p_show_venue boolean) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'title', s.party_title, 'date', s.party_date, 'time', s.party_time, 'notes', s.party_notes,
    'deadline', s.rsvp_deadline, 'open', now() <= s.rsvp_deadline,
    'going', (select count(*) from public.rsvps where attending),
    'venue_announced', s.party_venue <> '',
    'venue', case when p_show_venue then s.party_venue end,
    'address', case when p_show_venue then s.party_address end,
    'map_url', case when p_show_venue then s.party_map_url end
  ) from public.settings s where s.id = 1
$$;
