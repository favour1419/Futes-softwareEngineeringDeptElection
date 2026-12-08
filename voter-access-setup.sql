create extension if not exists pgcrypto;

alter table public.voters drop column if exists gmail;
alter table public.voters drop column if exists gmail_verified_at;
alter table public.admins drop column if exists gmail;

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

  return 'ok';
end;
$$;

revoke all on function public.set_voter_access_code(text, text) from public;
grant execute on function public.set_voter_access_code(text, text) to authenticated;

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
