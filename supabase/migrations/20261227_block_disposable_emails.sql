-- Supabase Auth Hook: Block disposable/temporary email domains before user creation.
-- Apply in Supabase SQL Editor, then enable in:
--   Authentication -> Hooks -> Before User Created -> Postgres Function -> public.hook_block_disposable_email

create table if not exists public.blocked_email_domains (
  domain text primary key,
  created_at timestamptz not null default now()
);

alter table public.blocked_email_domains enable row level security;

-- Lock down table to service/auth admin only (no direct client reads/writes needed).
revoke all on table public.blocked_email_domains from anon, authenticated;

insert into public.blocked_email_domains (domain) values
  ('10minutemail.com'),
  ('10minutemail.net'),
  ('guerrillamail.com'),
  ('guerrillamail.net'),
  ('guerrillamail.org'),
  ('guerrillamailblock.com'),
  ('sharklasers.com'),
  ('grr.la'),
  ('mailinator.com'),
  ('maildrop.cc'),
  ('tempmail.com'),
  ('temp-mail.org'),
  ('temp-mail.io'),
  ('throwawaymail.com'),
  ('yopmail.com'),
  ('yopmail.fr'),
  ('yopmail.net'),
  ('getnada.com'),
  ('nada.email'),
  ('dispostable.com'),
  ('fakeinbox.com'),
  ('trashmail.com'),
  ('trashmail.net'),
  ('mohmal.com'),
  ('mailnesia.com'),
  ('mintemail.com'),
  ('mytemp.email'),
  ('emailondeck.com'),
  ('burnermail.io'),
  ('inboxbear.com'),
  ('moakt.com'),
  ('tmpmail.org'),
  ('tmpmail.net')
on conflict (domain) do nothing;

create or replace function public.hook_block_disposable_email(event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  user_email text;
  email_domain text;
begin
  user_email := lower(trim(coalesce(event->'user'->>'email', '')));
  if user_email = '' or position('@' in user_email) = 0 then
    return jsonb_build_object(
      'error', jsonb_build_object(
        'http_code', 400,
        'message', 'Please enter a valid email address.'
      )
    );
  end if;

  email_domain := split_part(user_email, '@', 2);

  if exists (
    select 1
    from public.blocked_email_domains b
    where email_domain = b.domain
       or email_domain like ('%.' || b.domain)
  ) then
    return jsonb_build_object(
      'error', jsonb_build_object(
        'http_code', 403,
        'message', 'Temporary or disposable email addresses are not allowed.'
      )
    );
  end if;

  return '{}'::jsonb;
end;
$$;

grant usage on schema public to supabase_auth_admin;
grant execute on function public.hook_block_disposable_email(jsonb) to supabase_auth_admin;
revoke execute on function public.hook_block_disposable_email(jsonb) from authenticated, anon, public;
grant select on table public.blocked_email_domains to supabase_auth_admin;
