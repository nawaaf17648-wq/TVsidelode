-- Telegram alerts, install log and update notice. Run after update-files.sql. Safe to run more than once.
do $$ begin
  create extension if not exists pg_net;
exception when others then raise notice 'pg_net is not available: Telegram alerts stay off';
end $$;

create table if not exists public.app_config(key text primary key, value text not null);
create table if not exists public.app_installs(
  id bigserial primary key,
  user_id uuid references public.app_users(id) on delete set null,
  username text not null, app_name text, tv_brand text,
  created_at timestamptz not null default now());
alter table public.app_config enable row level security;
alter table public.app_installs enable row level security;
revoke all on public.app_config, public.app_installs from public, anon, authenticated;

-- a failed alert must never stop a sign-up or an install
create or replace function public.app_notify(p_text text) returns void
language plpgsql security definer set search_path = public as $$
declare bot text; chat text;
begin
  select value into bot from app_config where key = 'telegram_token';
  select value into chat from app_config where key = 'telegram_chat';
  if bot is null or chat is null then return; end if;
  execute 'select net.http_post(url := $1, body := $2)'
    using 'https://api.telegram.org/bot' || bot || '/sendMessage',
          jsonb_build_object('chat_id', chat, 'text', p_text);
exception when others then null;
end $$;

create or replace function public.app_on_user_change() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.is_owner then return new; end if;
  if tg_op = 'INSERT' then
    perform app_notify('🆕 حساب جديد: ' || new.username);
  else
    if new.requested_at is not null
       and (old.requested_at is null or old.requested_at < now() - interval '10 minutes') then
      perform app_notify('💰 ' || new.username || ' يقول إنه دفع');
    end if;
    if new.files_left = 0 and old.files_left = 1 then
      perform app_notify('📦 ' || new.username || ' خلصت ملفاته');
    end if;
  end if;
  return new;
end $$;
drop trigger if exists app_user_alerts on public.app_users;
create trigger app_user_alerts after insert or update on public.app_users
  for each row execute function public.app_on_user_change();

-- called by the app after each successful install (older app versions send only the token)
drop function if exists public.app_use_file(text);
create or replace function public.app_use_file(p_token text, p_app text default null, p_brand text default null)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare u app_users;
begin
  u := app_session_user(p_token);
  if u.id is null then return json_build_object('error', 'signed_out'); end if;
  insert into app_installs(user_id, username, app_name, tv_brand)
    values (u.id, u.username, left(p_app, 100), left(p_brand, 20));
  update app_users set files_left = files_left - 1 where id = u.id and not is_owner and files_left > 0;
  select * into u from app_users where id = u.id;
  return json_build_object('user', app_profile(u));
end $$;

create or replace function public.app_admin_log(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me app_users;
begin
  me := app_session_user(p_token);
  if me.is_owner is not true then return json_build_object('error', 'forbidden'); end if;
  return json_build_object('log', coalesce((
    select json_agg(json_build_object('id', l.id, 'username', l.username, 'app', l.app_name, 'brand', l.tv_brand,
        'at', floor(extract(epoch from l.created_at))::bigint, 'files_left', u.files_left) order by l.id desc)
    from (select * from app_installs order by id desc limit 100) l
    left join app_users u on u.id = l.user_id), '[]'::json));
end $$;

create or replace function public.app_version() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('release', coalesce(
    (select json_object_agg(key, value) from app_config
     where key in ('ios', 'ios_url', 'android', 'android_url')), '{}'::json))
$$;

create or replace function public.app_set_release(p_token text, p_platform text, p_version text, p_url text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare me app_users;
begin
  me := app_session_user(p_token);
  if me.is_owner is not true then return json_build_object('error', 'forbidden'); end if;
  if p_platform is null or p_platform not in ('ios', 'android')
     or p_version is null or p_version !~ '^[0-9]{1,4}(\.[0-9]{1,4}){0,2}$'
     or p_url is null or p_url !~ '^https://[^ ]+$' or length(p_url) > 300 then
    return json_build_object('error', 'bad_request');
  end if;
  insert into app_config(key, value) values (p_platform, p_version), (p_platform || '_url', p_url)
    on conflict (key) do update set value = excluded.value;
  return json_build_object('ok', true);
end $$;

revoke execute on function
  public.app_notify(text), public.app_on_user_change(), public.app_use_file(text, text, text),
  public.app_admin_log(text), public.app_version(), public.app_set_release(text, text, text, text)
  from public, anon, authenticated;
grant execute on function
  public.app_use_file(text, text, text), public.app_admin_log(text),
  public.app_version(), public.app_set_release(text, text, text, text)
  to anon;
