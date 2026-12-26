-- TV Sideload: accounts and subscriptions. Safe to run more than once.
-- Run update-files.sql after this file (running this one again brings back the old month packages).
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.app_users (
  id uuid primary key default gen_random_uuid(),
  username text not null unique,
  password_hash text not null,
  is_owner boolean not null default false,
  blocked boolean not null default false,
  expires_at timestamptz,
  failed_logins int not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.app_sessions (
  token_hash text primary key,
  user_id uuid not null references public.app_users(id) on delete cascade,
  expires_at timestamptz not null default now() + interval '60 days'
);

-- Nobody reads or writes the tables directly: RLS on, no policies, no grants.
alter table public.app_users enable row level security;
alter table public.app_sessions enable row level security;
revoke all on public.app_users, public.app_sessions from public, anon, authenticated;

create or replace function public.app_profile(u public.app_users) returns json
language sql stable set search_path = public as $$
  select json_build_object(
    'id', u.id, 'username', u.username, 'is_owner', u.is_owner,
    'expires_at', floor(extract(epoch from u.expires_at)),
    'status', case
      when u.is_owner then 'owner'
      when u.blocked then 'blocked'
      when u.expires_at is null then 'pending'
      when u.expires_at > now() then 'active'
      else 'expired' end)
$$;

create or replace function public.app_new_session(p_user uuid) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare t text := encode(gen_random_bytes(32), 'hex');
begin
  delete from app_sessions where expires_at < now();
  insert into app_sessions(token_hash, user_id) values (encode(digest(t, 'sha256'), 'hex'), p_user);
  return t;
end $$;

create or replace function public.app_session_user(p_token text) returns public.app_users
language sql stable security definer set search_path = public, extensions as $$
  select u.* from app_users u join app_sessions s on s.user_id = u.id
  where s.token_hash = encode(digest(p_token, 'sha256'), 'hex') and s.expires_at > now()
$$;

create or replace function public.app_register(p_username text, p_password text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare name text := lower(trim(p_username)); u app_users;
begin
  if name is null or name !~ '^[a-z0-9_.]{3,20}$' then return json_build_object('error', 'bad_username'); end if;
  if p_password is null or length(p_password) < 8 or octet_length(p_password) > 72 then
    return json_build_object('error', 'bad_password');
  end if;
  -- limit sign-up spam
  if (select count(*) from app_users where expires_at is null and not is_owner) >= 200 then
    return json_build_object('error', 'closed');
  end if;
  insert into app_users(username, password_hash) values (name, crypt(p_password, gen_salt('bf', 10)))
    on conflict (username) do nothing returning * into u;
  if u.id is null then return json_build_object('error', 'taken'); end if;
  return json_build_object('token', app_new_session(u.id), 'user', app_profile(u));
end $$;

create or replace function public.app_login(p_username text, p_password text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare u app_users;
begin
  select * into u from app_users where username = lower(trim(p_username)) for update;
  if u.id is null then return json_build_object('error', 'bad_credentials'); end if;
  if u.locked_until > now() then return json_build_object('error', 'locked'); end if;
  if u.password_hash <> crypt(p_password, u.password_hash) then
    update app_users set
      failed_logins = case when failed_logins >= 4 then 0 else failed_logins + 1 end,
      locked_until = case when failed_logins >= 4 then now() + interval '15 minutes' end
    where id = u.id;
    return json_build_object('error', 'bad_credentials');
  end if;
  update app_users set failed_logins = 0, locked_until = null where id = u.id;
  return json_build_object('token', app_new_session(u.id), 'user', app_profile(u));
end $$;

create or replace function public.app_me(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare u app_users;
begin
  u := app_session_user(p_token);
  if u.id is null then return json_build_object('error', 'signed_out'); end if;
  return json_build_object('user', app_profile(u));
end $$;

create or replace function public.app_logout(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
begin
  delete from app_sessions where token_hash = encode(digest(p_token, 'sha256'), 'hex');
  return json_build_object('ok', true);
end $$;

create or replace function public.app_admin_list(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me app_users;
begin
  me := app_session_user(p_token);
  if me.is_owner is not true then return json_build_object('error', 'forbidden'); end if;
  return json_build_object('users', coalesce((
    select json_agg(app_profile(u) order by (u.expires_at is null) desc, u.created_at desc)
    from app_users u where not u.is_owner), '[]'::json));
end $$;

-- p_action: grant (1, 3 or 12 months) | revoke | block | unblock | password | delete
create or replace function public.app_admin_action(
  p_token text, p_user uuid, p_action text, p_months int default null, p_password text default null) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me app_users;
begin
  me := app_session_user(p_token);
  if me.is_owner is not true then return json_build_object('error', 'forbidden'); end if;
  if not exists (select 1 from app_users where id = p_user and not is_owner) then
    return json_build_object('error', 'not_found');
  end if;
  if p_action = 'grant' and p_months in (1, 3, 12) then
    -- extends the current subscription if it has not ended yet
    update app_users set expires_at = greatest(coalesce(expires_at, now()), now()) + make_interval(months => p_months)
    where id = p_user;
  elsif p_action = 'revoke' then
    update app_users set expires_at = now() where id = p_user;
  elsif p_action in ('block', 'unblock') then
    update app_users set blocked = (p_action = 'block') where id = p_user;
  elsif p_action = 'password' and length(p_password) >= 8 and octet_length(p_password) <= 72 then
    update app_users set password_hash = crypt(p_password, gen_salt('bf', 10)), failed_logins = 0, locked_until = null
    where id = p_user;
    delete from app_sessions where user_id = p_user;
  elsif p_action = 'delete' then
    delete from app_users where id = p_user;
  else
    return json_build_object('error', 'bad_request');
  end if;
  return json_build_object('ok', true);
end $$;

revoke execute on function
  public.app_profile(public.app_users), public.app_new_session(uuid), public.app_session_user(text),
  public.app_register(text, text), public.app_login(text, text), public.app_me(text), public.app_logout(text),
  public.app_admin_list(text), public.app_admin_action(text, uuid, text, int, text)
  from public, anon, authenticated;

grant execute on function
  public.app_register(text, text), public.app_login(text, text), public.app_me(text), public.app_logout(text),
  public.app_admin_list(text), public.app_admin_action(text, uuid, text, int, text)
  to anon;
