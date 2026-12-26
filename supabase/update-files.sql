-- Packages counted in files instead of months. Run after setup.sql. Safe to run more than once.
alter table public.app_users add column if not exists files_left int;
alter table public.app_users add column if not exists requested_at timestamptz;

create or replace function public.app_profile(u public.app_users) returns json
language sql stable set search_path = public as $$
  select json_build_object(
    'id', u.id, 'username', u.username, 'is_owner', u.is_owner,
    'files_left', u.files_left,
    'requested', u.requested_at is not null,
    'status', case
      when u.is_owner then 'owner'
      when u.blocked then 'blocked'
      when u.files_left is null then 'pending'
      when u.files_left > 0 then 'active'
      else 'expired' end)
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
  if (select count(*) from app_users where files_left is null and not is_owner) >= 200 then
    return json_build_object('error', 'closed');
  end if;
  insert into app_users(username, password_hash) values (name, crypt(p_password, gen_salt('bf', 10)))
    on conflict (username) do nothing returning * into u;
  if u.id is null then return json_build_object('error', 'taken'); end if;
  return json_build_object('token', app_new_session(u.id), 'user', app_profile(u));
end $$;

-- called by the app after each successful install
create or replace function public.app_use_file(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare u app_users;
begin
  u := app_session_user(p_token);
  if u.id is null then return json_build_object('error', 'signed_out'); end if;
  update app_users set files_left = files_left - 1 where id = u.id and not is_owner and files_left > 0;
  select * into u from app_users where id = u.id;
  return json_build_object('user', app_profile(u));
end $$;

-- the "I have paid" button
create or replace function public.app_request(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare u app_users;
begin
  u := app_session_user(p_token);
  if u.id is null then return json_build_object('error', 'signed_out'); end if;
  update app_users set requested_at = now() where id = u.id returning * into u;
  return json_build_object('user', app_profile(u));
end $$;

create or replace function public.app_admin_list(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me app_users;
begin
  me := app_session_user(p_token);
  if me.is_owner is not true then return json_build_object('error', 'forbidden'); end if;
  return json_build_object('users', coalesce((
    select json_agg(app_profile(u)
      order by (u.requested_at is not null) desc, (coalesce(u.files_left, 0) <= 0) desc, u.created_at desc)
    from app_users u where not u.is_owner), '[]'::json));
end $$;

-- p_action: grant (5, 10, 15 or 20 files) | revoke | block | unblock | password | delete
drop function if exists public.app_admin_action(text, uuid, text, int, text);
create or replace function public.app_admin_action(
  p_token text, p_user uuid, p_action text, p_files int default null, p_password text default null) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me app_users;
begin
  me := app_session_user(p_token);
  if me.is_owner is not true then return json_build_object('error', 'forbidden'); end if;
  if not exists (select 1 from app_users where id = p_user and not is_owner) then
    return json_build_object('error', 'not_found');
  end if;
  if p_action = 'grant' and p_files in (5, 10, 15, 20) then
    -- added to whatever is left
    update app_users set files_left = coalesce(files_left, 0) + p_files, requested_at = null where id = p_user;
  elsif p_action = 'revoke' then
    update app_users set files_left = 0, requested_at = null where id = p_user;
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
  public.app_use_file(text), public.app_request(text),
  public.app_admin_action(text, uuid, text, int, text)
  from public, anon, authenticated;

grant execute on function
  public.app_use_file(text), public.app_request(text),
  public.app_admin_action(text, uuid, text, int, text)
  to anon;
