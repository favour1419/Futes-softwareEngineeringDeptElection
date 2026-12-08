create extension if not exists pgcrypto;

alter table public.voters drop column if exists gmail;
alter table public.voters drop column if exists gmail_verified_at;
alter table public.admins drop column if exists gmail;
alter table public.voters add column if not exists whatsapp_phone text;
alter table public.voters add column if not exists whatsapp_sent_at timestamptz;

drop function if exists public.verify_email_code(text, text, text);
drop function if exists public.set_voter_gmail(text, text);
drop function if exists public.set_admin_gmail(text);
drop table if exists public.verification_codes;
drop table if exists public.voter_notification_deliveries;

create table if not exists public.voter_access_codes (
  matric text primary key,
  code_hash text not null unique,
  generated_at timestamptz not null default now()
);

alter table public.voter_access_codes drop column if exists sent_at;
alter table public.voter_access_codes enable row level security;
revoke all on table public.voter_access_codes from anon, authenticated;
grant all on table public.voter_access_codes to service_role;

create or replace function public.sync_voter_access_code_matric()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'DELETE' then
    delete from public.voter_access_codes where matric = old.matric;
    return old;
  elsif tg_op = 'UPDATE' and old.matric is distinct from new.matric then
    update public.voter_access_codes
      set matric = new.matric
      where matric = old.matric;
    return new;
  end if;
  return new;
end;
$$;

drop trigger if exists sync_voter_access_code_matric on public.voters;
create trigger sync_voter_access_code_matric
after update of matric or delete on public.voters
for each row execute function public.sync_voter_access_code_matric();

create or replace function public.verify_voter_access_code(p_matric text, p_code text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  stored_hash text;
begin
  p_matric := trim(p_matric);
  p_code := trim(p_code);

  if p_matric is null or p_matric = '' or p_code is null or p_code !~ '^[0-9]{6}$' then
    return 'invalid';
  end if;

  select code_hash into stored_hash
  from public.voter_access_codes
  where matric = p_matric;

  if stored_hash is null then
    return 'invalid';
  end if;

  if stored_hash <> encode(digest(p_code, 'sha256'), 'hex') then
    return 'invalid';
  end if;

  return 'ok';
end;
$$;

revoke all on function public.verify_voter_access_code(text, text) from public;
grant execute on function public.verify_voter_access_code(text, text) to anon, authenticated;

create or replace function public.set_voter_access_code(p_matric text, p_code text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  normalized_matric text := trim(p_matric);
  normalized_code text := trim(p_code);
  supplied_hash text;
begin
  if auth.uid() is null or not exists (
    select 1 from public.admins where user_id = auth.uid()
  ) then
    return 'unauthorized';
  end if;

  if normalized_matric is null or normalized_matric = '' then
    return 'unknown';
  end if;
  if normalized_code is null or normalized_code !~ '^[0-9]{6}$' then
    return 'invalid';
  end if;
  if not exists (select 1 from public.voters where matric = normalized_matric) then
    return 'unknown';
  end if;

  supplied_hash := encode(digest(normalized_code, 'sha256'), 'hex');
  if exists (
    select 1 from public.voter_access_codes
    where code_hash = supplied_hash and matric <> normalized_matric
  ) then
    return 'duplicate';
  end if;

  insert into public.voter_access_codes (matric, code_hash, generated_at)
  values (normalized_matric, supplied_hash, now())
  on conflict (matric) do update
    set code_hash = excluded.code_hash,
        generated_at = excluded.generated_at;

  update public.voters set whatsapp_sent_at = null where matric = normalized_matric;
  return 'ok';
end;
$$;

revoke all on function public.set_voter_access_code(text, text) from public;
grant execute on function public.set_voter_access_code(text, text) to authenticated;

create or replace function public.set_voter_whatsapp_phone(p_matric text, p_phone text)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  normalized_matric text := trim(p_matric);
  raw_phone text := trim(coalesce(p_phone, ''));
  normalized_phone text := regexp_replace(trim(coalesce(p_phone, '')), '[^0-9]', '', 'g');
begin
  if auth.uid() is null or not exists (
    select 1 from public.admins where user_id = auth.uid()
  ) then
    return 'unauthorized';
  end if;

  if normalized_matric is null or normalized_matric = '' then
    return 'unknown';
  end if;
  if raw_phone <> '' and p_phone !~ '^\+?[0-9][0-9 ().-]*$' then
    return 'invalid';
  end if;
  if raw_phone <> '' then
    if length(normalized_phone) = 11 and left(normalized_phone, 1) = '0' then
      normalized_phone := '234' || substring(normalized_phone from 2);
    elsif length(normalized_phone) = 10 then
      normalized_phone := '234' || normalized_phone;
    elsif length(normalized_phone) = 14 and left(normalized_phone, 4) = '2340' then
      normalized_phone := '234' || substring(normalized_phone from 5);
    elsif length(normalized_phone) = 13 and left(normalized_phone, 3) = '234' then
      null;
    else
      return 'invalid';
    end if;
  end if;
  if not exists (select 1 from public.voters where matric = normalized_matric) then
    return 'unknown';
  end if;

  update public.voters
    set whatsapp_sent_at = case
          when whatsapp_phone is distinct from nullif(normalized_phone, '') then null
          else whatsapp_sent_at
        end,
        whatsapp_phone = nullif(normalized_phone, '')
    where matric = normalized_matric;

  return 'ok';
end;
$$;

revoke all on function public.set_voter_whatsapp_phone(text, text) from public;
grant execute on function public.set_voter_whatsapp_phone(text, text) to authenticated;

create or replace function public.mark_voter_whatsapp_sent(p_matric text)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  normalized_matric text := trim(p_matric);
begin
  if auth.uid() is null or not exists (
    select 1 from public.admins where user_id = auth.uid()
  ) then
    return 'unauthorized';
  end if;

  if not exists (select 1 from public.voters where matric = normalized_matric) then
    return 'unknown';
  end if;
  if not exists (
    select 1 from public.voters
    where matric = normalized_matric and nullif(whatsapp_phone, '') is not null
  ) then
    return 'no_phone';
  end if;
  if not exists (
    select 1 from public.voter_access_codes where matric = normalized_matric
  ) then
    return 'no_code';
  end if;

  update public.voters set whatsapp_sent_at = now() where matric = normalized_matric;
  return 'ok';
end;
$$;

revoke all on function public.mark_voter_whatsapp_sent(text) from public;
grant execute on function public.mark_voter_whatsapp_sent(text) to authenticated;

create or replace function public.regenerate_voter_access_code(p_matric text)
returns table(matric text, access_code text)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  normalized_matric text := trim(p_matric);
  candidate text;
  candidate_hash text;
  old_hash text;
  random_byte integer;
  updated_count integer;
begin
  if auth.uid() is null or not exists (
    select 1 from public.admins where user_id = auth.uid()
  ) then
    raise exception 'Only committee members can regenerate voter access codes.';
  end if;
  if not exists (
    select 1 from public.voters
    where public.voters.matric = normalized_matric
      and nullif(public.voters.whatsapp_phone, '') is not null
  ) then
    raise exception 'Voter or saved WhatsApp number was not found.';
  end if;

  select code_hash into old_hash
  from public.voter_access_codes
  where public.voter_access_codes.matric = normalized_matric;

  for attempt in 1..100 loop
    candidate := '';
    while length(candidate) < 6 loop
      random_byte := get_byte(gen_random_bytes(1), 0);
      if random_byte < 250 then
        candidate := candidate || (random_byte % 10)::text;
      end if;
    end loop;
    candidate_hash := encode(digest(candidate, 'sha256'), 'hex');
    if candidate_hash = old_hash then
      continue;
    end if;

    begin
      insert into public.voter_access_codes (matric, code_hash, generated_at)
      values (normalized_matric, candidate_hash, now())
      on conflict (matric) do update
        set code_hash = excluded.code_hash,
            generated_at = excluded.generated_at;
      get diagnostics updated_count = row_count;
    exception when unique_violation then
      updated_count := 0;
    end;

    if updated_count = 1 then
      update public.voters set whatsapp_sent_at = null where public.voters.matric = normalized_matric;
      matric := normalized_matric;
      access_code := candidate;
      return next;
      return;
    end if;
  end loop;

  raise exception 'Could not generate an unused 6-digit access code.';
end;
$$;

revoke all on function public.regenerate_voter_access_code(text) from public;
grant execute on function public.regenerate_voter_access_code(text) to authenticated;

create or replace function public.generate_missing_voter_access_codes()
returns table(matric text, access_code text)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  voter_row record;
  candidate text;
  candidate_hash text;
  random_byte integer;
  inserted_count integer;
  generated boolean;
begin
  if auth.uid() is null or not exists (
    select 1 from public.admins where user_id = auth.uid()
  ) then
    raise exception 'Only committee members can generate voter access codes.';
  end if;

  for voter_row in
    select v.matric
    from public.voters v
    where not exists (
      select 1 from public.voter_access_codes c where c.matric = v.matric
    )
    order by v.matric
  loop
    generated := false;

    for attempt in 1..100 loop
      candidate := '';
      while length(candidate) < 6 loop
        random_byte := get_byte(gen_random_bytes(1), 0);
        if random_byte < 250 then
          candidate := candidate || (random_byte % 10)::text;
        end if;
      end loop;

      candidate_hash := encode(digest(candidate, 'sha256'), 'hex');
      begin
        insert into public.voter_access_codes (matric, code_hash, generated_at)
        values (voter_row.matric, candidate_hash, now())
        on conflict do nothing;
        get diagnostics inserted_count = row_count;
      exception when unique_violation then
        inserted_count := 0;
      end;

      if inserted_count = 1 then
        matric := voter_row.matric;
        access_code := candidate;
        generated := true;
        return next;
        exit;
      end if;

      if exists (
        select 1 from public.voter_access_codes c where c.matric = voter_row.matric
      ) then
        generated := true;
        exit;
      end if;
    end loop;

    if not generated then
      raise exception 'Could not generate a unique access code for voter %.', voter_row.matric;
    end if;
  end loop;
end;
$$;

revoke all on function public.generate_missing_voter_access_codes() from public;
grant execute on function public.generate_missing_voter_access_codes() to authenticated;
