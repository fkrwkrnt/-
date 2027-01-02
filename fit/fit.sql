-- 운동·식단 노트 회원 (아이디 + PIN 6자리). 기록은 본인 로그인 토큰으로만 읽고 쓸 수 있어요.
-- 먼저 supabase.sql 이 적용돼 있어야 해요 (_guard, _fail, _clear 를 같이 써요).
create table if not exists public.fit_users(
  id uuid primary key default gen_random_uuid(),
  login text not null unique check (login ~ '^[a-z0-9_]{2,20}$'),
  name text not null check (char_length(name) between 1 and 12),
  pin_hash text not null,
  data jsonb,
  rev int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.fit_sessions(
  token_hash text primary key,               -- 토큰 원본은 저장하지 않아요
  user_id uuid not null references public.fit_users(id) on delete cascade,
  created_at timestamptz not null default now(),
  used_at timestamptz not null default now()
);
create index if not exists fit_sessions_user on public.fit_sessions(user_id);
-- 정책(policy)을 만들지 않아서 아무도 표를 직접 읽거나 쓸 수 없어요
alter table public.fit_users enable row level security;
alter table public.fit_sessions enable row level security;
revoke all on public.fit_users, public.fit_sessions from public, anon, authenticated;

create or replace function public._fit_open(p_user uuid) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare t text := encode(gen_random_bytes(32), 'hex');
begin
  delete from fit_sessions where used_at < now() - interval '180 days';
  insert into fit_sessions(token_hash, user_id) values (encode(digest(t, 'sha256'), 'hex'), p_user);
  return t;
end $$;
create or replace function public._fit_who(p_token text) returns uuid
language sql security definer set search_path = public, extensions as $$
  update fit_sessions set used_at = now()
   where token_hash = encode(digest(coalesce(p_token,''), 'sha256'), 'hex') and used_at > now() - interval '180 days'
  returning user_id;
$$;
create or replace function public._fit_expired() returns jsonb language sql immutable set search_path = public as $$
  select jsonb_build_object('error', '로그인이 풀렸어요. 다시 로그인해 주세요.', 'expired', true);
$$;
revoke all on function public._fit_open(uuid), public._fit_who(text), public._fit_expired() from public, anon, authenticated;

create or replace function public.fit_join(p_login text, p_name text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare l text := lower(btrim(coalesce(p_login,''))); n text := btrim(coalesce(p_name,'')); v uuid;
begin
  if l !~ '^[a-z0-9_]{2,20}$' then return jsonb_build_object('error','아이디는 영문 소문자·숫자·밑줄 2~20자로 정해 주세요.'); end if;
  if char_length(n) not between 1 and 12 then return jsonb_build_object('error','이름은 1~12자로 넣어 주세요.'); end if;
  if coalesce(p_pin,'') !~ '^[0-9]{6}$' then return jsonb_build_object('error','PIN은 숫자 6자리로 정해 주세요.'); end if;
  if p_pin ~ '^(.)\1{5}$' or p_pin in ('123456','654321') then return jsonb_build_object('error','너무 쉬운 PIN이에요. 다른 숫자로 정해 주세요.'); end if;
  if (select count(*) from fit_users where created_at > now() - interval '1 hour') >= 30 then
    return jsonb_build_object('error','지금은 가입이 너무 많아요. 한 시간 뒤에 다시 해 주세요.'); end if;
  insert into fit_users(login, name, pin_hash) values (l, n, crypt(p_pin, gen_salt('bf'))) on conflict (login) do nothing returning id into v;
  if v is null then return jsonb_build_object('error','이미 있는 아이디예요. 다른 아이디로 정해 주세요.'); end if;
  return jsonb_build_object('token', _fit_open(v), 'login', l, 'name', n, 'rev', 0, 'data', null);
end $$;

create or replace function public.fit_login(p_login text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u fit_users; k text;
begin
  select * into u from fit_users where login = lower(btrim(coalesce(p_login,'')));
  if u.id is null then return jsonb_build_object('error','아이디나 PIN이 맞지 않아요.'); end if;
  k := 'fit:' || u.id; perform _guard(k);
  if u.pin_hash <> crypt(coalesce(p_pin,''), u.pin_hash) then return _fail(k, '아이디나 PIN이 맞지 않아요.'); end if;
  perform _clear(k);
  return jsonb_build_object('token', _fit_open(u.id), 'login', u.login, 'name', u.name, 'rev', u.rev, 'data', u.data);
end $$;

create or replace function public.fit_load(p_token text, p_rev int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid := _fit_who(p_token); u fit_users;
begin
  if v is null then return _fit_expired(); end if;
  select * into u from fit_users where id = v;
  if u.rev = p_rev then return jsonb_build_object('rev', u.rev, 'same', true); end if;
  return jsonb_build_object('rev', u.rev, 'data', u.data);
end $$;

-- 다른 기기가 먼저 저장했으면 덮어쓰지 않고 최신 기록을 돌려줘요 (화면에서 합쳐서 다시 저장)
create or replace function public.fit_save(p_token text, p_rev int, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid := _fit_who(p_token); u fit_users;
begin
  if v is null then return _fit_expired(); end if;
  if jsonb_typeof(p_data) is distinct from 'object' or octet_length(p_data::text) > 3000000 then
    return jsonb_build_object('error','기록이 너무 커서 저장하지 못했어요.'); end if;
  select * into u from fit_users where id = v for update;
  if u.rev <> p_rev then return jsonb_build_object('conflict', true, 'rev', u.rev, 'data', u.data); end if;
  update fit_users set data = p_data, rev = rev + 1, updated_at = now() where id = v;
  return jsonb_build_object('rev', u.rev + 1);
end $$;

create or replace function public.fit_pin(p_token text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid := _fit_who(p_token);
begin
  if v is null then return _fit_expired(); end if;
  if coalesce(p_pin,'') !~ '^[0-9]{6}$' then return jsonb_build_object('error','PIN은 숫자 6자리로 정해 주세요.'); end if;
  if p_pin ~ '^(.)\1{5}$' or p_pin in ('123456','654321') then return jsonb_build_object('error','너무 쉬운 PIN이에요. 다른 숫자로 정해 주세요.'); end if;
  update fit_users set pin_hash = crypt(p_pin, gen_salt('bf')) where id = v;
  delete from fit_sessions where user_id = v and token_hash <> encode(digest(p_token, 'sha256'), 'hex');
  perform _clear('fit:' || v);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.fit_logout(p_token text) returns jsonb
language sql security definer set search_path = public, extensions as $$
  delete from fit_sessions where token_hash = encode(digest(coalesce(p_token,''), 'sha256'), 'hex');
  select jsonb_build_object('ok', true);
$$;

create or replace function public.fit_delete(p_token text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid := _fit_who(p_token); k text;
begin
  if v is null then return _fit_expired(); end if;
  k := 'fit:' || v; perform _guard(k);
  if not exists (select 1 from fit_users where id = v and pin_hash = crypt(coalesce(p_pin,''), pin_hash)) then return _fail(k, 'PIN이 맞지 않아요.'); end if;
  perform _clear(k);
  delete from fit_users where id = v;
  return jsonb_build_object('ok', true);
end $$;

grant execute on function public.fit_join(text,text,text), public.fit_login(text,text), public.fit_load(text,int),
  public.fit_save(text,int,jsonb), public.fit_pin(text,text), public.fit_logout(text), public.fit_delete(text,text) to anon, authenticated;
