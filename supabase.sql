-- =====================================================================
--  우리끼리 운동 기록 (테니스 + 런닝) - Supabase 데이터베이스 설정
--  사용법: Supabase 대시보드 → SQL Editor → 이 파일 전체를 붙여넣고 Run
--  ※ 처음 설치할 때는 맨 아래 '여기에_운영자_비밀번호'를 꼭 바꾼 뒤 실행하세요.
--  ※ 이미 운영 중인 DB에 다시 실행해도 데이터는 그대로 남아요. (여러 번 실행해도 안전)
--  ※ 업데이트할 때는 index.html을 먼저 배포한 뒤 이 파일을 실행하세요.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- 테이블 ----------
create table if not exists public.players (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 20),
  pin_hash    text,
  guest       boolean not null default false,
  created_at  timestamptz not null default now()
);
create unique index if not exists players_name_key on public.players (lower(name));

-- 참가 종목 (테니스 / 런닝)
alter table public.players add column if not exists sports text[] not null default '{tennis}';
do $$ begin
  alter table public.players add constraint players_sports_check
    check (cardinality(sports) >= 1 and sports <@ array['tennis','running']);
exception when duplicate_object then null; end $$;

create table if not exists public.matches (
  id            uuid primary key default gen_random_uuid(),
  type          text not null check (type in ('singles','doubles')),
  a             uuid[] not null,
  b             uuid[] not null,
  sets          jsonb not null,
  winner        text not null,             -- 'A' 승 / 'B' 승 / 'D' 무승부(세트 수 동률)
  played_on     date not null default current_date,
  reported_by   uuid references public.players(id) on delete set null,
  status        text not null default 'pending' check (status in ('pending','confirmed')),
  created_at    timestamptz not null default now(),
  confirmed_at  timestamptz
);
create index if not exists matches_reported_by_idx on public.matches (reported_by);
-- 무승부('D') 허용
alter table public.matches drop constraint if exists matches_winner_check;
alter table public.matches add constraint matches_winner_check check (winner in ('A','B','D'));
-- 리그전(정기전) 경기 표시
alter table public.matches add column if not exists is_official boolean not null default false;

create table if not exists public.runs (
  id            uuid primary key default gen_random_uuid(),
  player_id     uuid not null references public.players(id) on delete cascade,
  run_date      date not null,
  distance_km   numeric not null check (distance_km > 0 and distance_km <= 200),
  duration_sec  int not null check (duration_sec > 0 and duration_sec <= 86400),
  memo          text check (memo is null or char_length(memo) <= 60),
  created_at    timestamptz not null default now()
);
create index if not exists runs_player_idx on public.runs (player_id);
create index if not exists runs_date_idx on public.runs (run_date);

create table if not exists public.settings (
  id            int primary key default 1 check (id = 1),
  ranking_mode  text not null default 'winrate' check (ranking_mode in ('winrate','elo')),
  min_games     int  not null default 0 check (min_games between 0 and 50),
  admin_hash    text not null
);
-- 리그전 경기의 레이팅 가중치 (1~5배)
alter table public.settings add column if not exists official_mult numeric not null default 2;

-- PIN / 운영자 비밀번호 실패 기록 (아무도 직접 읽거나 쓸 수 없음)
create table if not exists public.auth_fails (
  key           text primary key,          -- 'p:<선수 id>' 또는 'admin'
  fails         int not null default 0,
  locked_until  timestamptz,
  updated_at    timestamptz not null default now()
);

-- ---------- 접근 권한 ----------
-- 누구나 읽을 수 있지만, 쓰기는 아래 함수(PIN/운영자 비밀번호 검사)로만 가능
alter table public.players    enable row level security;
alter table public.matches    enable row level security;
alter table public.runs       enable row level security;
alter table public.settings   enable row level security;
alter table public.auth_fails enable row level security;

revoke all on public.players, public.settings, public.matches, public.runs, public.auth_fails
  from anon, authenticated;
grant select on public.matches, public.runs to anon, authenticated;
drop policy if exists "matches are public" on public.matches;
create policy "matches are public" on public.matches for select using (true);
drop policy if exists "runs are public" on public.runs;
create policy "runs are public" on public.runs for select using (true);

-- PIN과 운영자 비밀번호 열은 읽을 수 없게 열 단위로만 공개
grant select (id, name, guest, created_at, sports) on public.players to anon, authenticated;
grant select (ranking_mode, min_games, official_mult) on public.settings to anon, authenticated;
drop policy if exists "players are public" on public.players;
create policy "players are public" on public.players for select using (true);
drop policy if exists "settings are public" on public.settings;
create policy "settings are public" on public.settings for select using (true);

create or replace view public.v_players with (security_invoker = on) as
  select id, name, guest, created_at, sports from public.players;
create or replace view public.v_settings with (security_invoker = on) as
  select ranking_mode, min_games, official_mult from public.settings;
revoke all on public.v_players, public.v_settings from anon, authenticated;
grant select on public.v_players, public.v_settings to anon, authenticated;

-- ---------- 이전 버전 함수 정리 ----------
-- 반환 형식이 바뀐 함수는 먼저 지워야 다시 만들 수 있어요.
drop function if exists public._auth(uuid, text);
drop function if exists public._admin(text);
drop function if exists public.join_league(text, text);
drop function if exists public.login(text, text);
drop function if exists public.rename_me(uuid, text, text);
drop function if exists public.report_match(uuid, text, text, uuid[], uuid[], jsonb, date);
drop function if exists public.report_match(uuid, text, text, uuid[], uuid[], jsonb, date, boolean);
drop function if exists public.admin_report_match(text, text, uuid[], uuid[], jsonb, date);
drop function if exists public.admin_report_match(text, text, uuid[], uuid[], jsonb, date, boolean);
drop function if exists public.admin_settings(text, text, int, numeric);
drop function if exists public.admin_set_official(text, uuid, boolean);
drop function if exists public.cancel_match(uuid, text, uuid);
drop function if exists public.add_sport(uuid, text, text);
drop function if exists public.add_run(uuid, text, date, numeric, int, text);
drop function if exists public.delete_run(uuid, text, uuid);
drop function if exists public.admin_login(text);
drop function if exists public.admin_confirm(text, uuid[]);
drop function if exists public.admin_unconfirm(text, uuid);
drop function if exists public.admin_delete_match(text, uuid);
drop function if exists public.admin_delete_run(text, uuid);
drop function if exists public.admin_settings(text, text, int);
drop function if exists public.admin_add_guest(text, text);
drop function if exists public.admin_rename(text, uuid, text);
drop function if exists public.admin_reset_pin(text, uuid, text);
drop function if exists public.admin_change_password(text, text);

-- ---------- 틀린 시도 제한 ----------
-- 5번 연속 틀리면 15분 잠금, 그 뒤로 5번 더 틀릴 때마다 잠금 시간이 2배 (최대 24시간).
-- 맞히면 기록이 지워져요.
--
-- 왜 틀렸을 때 오류(raise) 대신 {"error": "..."} 를 돌려주나요?
--   오류를 내면 그 요청에서 바꾼 내용이 전부 취소돼서 '틀린 횟수' 기록까지 사라져요.
--   그래서 틀린 경우에는 정상 응답으로 오류 문구를 돌려주고, 화면(index.html)의 rpc()가
--   이 값을 오류로 바꿔 보여줘요.

create or replace function public._guard(p_key text) returns void
language plpgsql security definer set search_path = public as $$
declare u timestamptz;
begin
  select locked_until into u from auth_fails where key = p_key;
  if u is not null and u > now() then
    raise exception '여러 번 틀려서 잠시 잠겼어요. 약 %분 뒤에 다시 시도해 주세요.',
      greatest(1, ceil(extract(epoch from (u - now())) / 60))::int;
  end if;
end $$;

create or replace function public._fail(p_key text, p_msg text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare f int;
begin
  insert into auth_fails as t (key, fails, updated_at) values (p_key, 1, now())
  on conflict (key) do update set fails = t.fails + 1, updated_at = now()
  returning fails into f;
  if f % 5 = 0 then
    update auth_fails
       set locked_until = now() + least(interval '24 hours', interval '15 minutes' * power(2, f / 5 - 1))
     where key = p_key;
    return jsonb_build_object('error', p_msg || ' 5번 틀려서 잠시 잠겼어요.');
  end if;
  return jsonb_build_object('error', p_msg || format(' (%s번 더 틀리면 잠시 잠겨요)', 5 - f % 5));
end $$;

create or replace function public._clear(p_key text) returns void
language sql security definer set search_path = public as $$
  delete from auth_fails where key = p_key;
$$;

-- ---------- 내부 검사 함수 ----------
-- 맞으면 null, 틀리면 {"error": ...} 를 돌려줌. 호출한 함수는 이 값을 그대로 돌려주면 돼요.
create or replace function public._auth(p_player uuid, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare k text := 'p:' || coalesce(p_player::text, '');
begin
  perform _guard(k);
  if exists (select 1 from players
             where id = p_player and pin_hash is not null and pin_hash = crypt(coalesce(p_pin,''), pin_hash)) then
    perform _clear(k);
    return null;
  end if;
  if not exists (select 1 from players where id = p_player) then
    raise exception '로그인 정보가 맞지 않아요. 다시 로그인해 주세요.';
  end if;
  return _fail(k, '로그인 정보가 맞지 않아요. 다시 로그인해 주세요.');
end $$;

create or replace function public._admin(p_pw text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform _guard('admin');
  if exists (select 1 from settings where admin_hash = crypt(coalesce(p_pw,''), admin_hash)) then
    perform _clear('admin');
    return null;
  end if;
  return _fail('admin', '운영자 비밀번호가 맞지 않아요.');
end $$;

create or replace function public._clean_name(p_name text) returns text
language plpgsql immutable set search_path = public as $$
declare n text := btrim(coalesce(p_name,''));
begin
  if char_length(n) < 1 or char_length(n) > 20 then
    raise exception '이름은 1~20자로 입력해 주세요.';
  end if;
  return n;
end $$;

create or replace function public._check_pin(p_pin text) returns void
language plpgsql immutable set search_path = public as $$
begin
  if coalesce(p_pin,'') !~ '^[0-9]{4,6}$' then
    raise exception 'PIN은 숫자 4~6자리로 정해 주세요.';
  end if;
end $$;

revoke all on function public._auth(uuid,text), public._admin(text), public._guard(text),
  public._fail(text,text), public._clear(text) from public, anon, authenticated;
revoke all on function public._clean_name(text), public._check_pin(text) from public, anon, authenticated;

-- ---------- 참가자 함수 ----------
-- 처음 참가 (운영자가 미리 이름만 등록해 둔 선수라면 그 이름을 이어받음)
create or replace function public.join_league(p_name text, p_pin text, p_sports text[] default '{tennis}')
returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare n text := _clean_name(p_name); v uuid; g boolean; h text;
  sp text[] := array(select distinct x from unnest(coalesce(p_sports,'{}')) x where x in ('tennis','running'));
begin
  perform _check_pin(p_pin);
  if cardinality(sp) = 0 then raise exception '참가할 운동을 하나 이상 골라 주세요.'; end if;
  select id, guest, pin_hash into v, g, h from players where lower(name) = lower(n);
  if v is not null then
    if g and h is null then
      update players set pin_hash = crypt(p_pin, gen_salt('bf')), guest = false,
        sports = array(select distinct x from unnest(sports || sp) x) where id = v;
      return v;
    end if;
    raise exception '이미 있는 이름이에요. 본인이라면 ‘로그인’을 눌러 주세요.';
  end if;
  insert into players(name, pin_hash, sports) values (n, crypt(p_pin, gen_salt('bf')), sp) returning id into v;
  return v;
end $$;

create or replace function public.login(p_name text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid; h text; k text;
begin
  select id, pin_hash into v, h from players where lower(name) = lower(btrim(coalesce(p_name,'')));
  if v is null or h is null then raise exception '이름 또는 PIN이 맞지 않아요.'; end if;
  k := 'p:' || v;
  perform _guard(k);
  if h = crypt(coalesce(p_pin,''), h) then
    perform _clear(k);
    return to_jsonb(v);
  end if;
  return _fail(k, '이름 또는 PIN이 맞지 않아요.');
end $$;

create or replace function public.rename_me(p_player uuid, p_pin text, p_name text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare n text := _clean_name(p_name); e jsonb;
begin
  e := _auth(p_player, p_pin); if e is not null then return e; end if;
  if exists (select 1 from players where lower(name) = lower(n) and id <> p_player) then
    raise exception '이미 있는 이름이에요.';
  end if;
  update players set name = n where id = p_player;
  return null;
end $$;

create or replace function public.add_sport(p_player uuid, p_pin text, p_sport text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _auth(p_player, p_pin); if e is not null then return e; end if;
  if p_sport not in ('tennis','running') then raise exception '운동 종류가 올바르지 않아요.'; end if;
  update players set sports = array(select distinct x from unnest(sports || array[p_sport]) x) where id = p_player;
  return null;
end $$;

-- 경기 결과 올리기 (본인이 뛴 경기만). 세트 수가 같으면 무승부('D')
create or replace function public.report_match(
  p_player uuid, p_pin text, p_type text, p_a uuid[], p_b uuid[], p_sets jsonb, p_date date, p_official boolean default false
) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  n int := case when p_type = 'singles' then 1 when p_type = 'doubles' then 2 else 0 end;
  allp uuid[] := coalesce(p_a,'{}') || coalesce(p_b,'{}');
  s jsonb; x int; y int; sa int := 0; sb int := 0; clean jsonb := '[]'::jsonb; v uuid; e jsonb;
begin
  e := _auth(p_player, p_pin); if e is not null then return e; end if;
  if n = 0 then raise exception '경기 종류가 올바르지 않아요.'; end if;
  if coalesce(cardinality(p_a),0) <> n or coalesce(cardinality(p_b),0) <> n then
    raise exception '선수 수가 경기 종류와 맞지 않아요.';
  end if;
  if (select count(distinct u) from unnest(allp) u) <> cardinality(allp) then
    raise exception '같은 선수를 두 번 고를 수 없어요.';
  end if;
  if (select count(*) from players where id = any(allp)) <> cardinality(allp) then
    raise exception '등록되지 않은 선수가 있어요.';
  end if;
  if not (p_player = any(allp)) then
    raise exception '내가 뛴 경기만 올릴 수 있어요.';
  end if;
  if p_date is null or p_date > current_date + 1 or p_date < current_date - 365 then
    raise exception '경기 날짜를 확인해 주세요.';
  end if;
  if jsonb_typeof(p_sets) <> 'array' or jsonb_array_length(p_sets) not between 1 and 5 then
    raise exception '세트 스코어를 1~5세트로 입력해 주세요.';
  end if;
  for s in select value from jsonb_array_elements(p_sets) loop
    if jsonb_typeof(s) <> 'array' or jsonb_array_length(s) <> 2
       or jsonb_typeof(s->0) <> 'number' or jsonb_typeof(s->1) <> 'number' then
      raise exception '세트 스코어 형식이 올바르지 않아요.';
    end if;
    x := (s->>0)::numeric::int; y := (s->>1)::numeric::int;
    if x < 0 or y < 0 or x > 99 or y > 99 or (x = 0 and y = 0) then
      raise exception '세트 스코어를 확인해 주세요.';
    end if;
    if x > y then sa := sa + 1; elsif y > x then sb := sb + 1; end if;
    clean := clean || jsonb_build_array(jsonb_build_array(x, y));
  end loop;
  insert into matches(type, a, b, sets, winner, played_on, reported_by, is_official)
  values (p_type, p_a, p_b, clean, case when sa > sb then 'A' when sb > sa then 'B' else 'D' end, p_date, p_player, coalesce(p_official,false))
  returning id into v;
  return to_jsonb(v);
end $$;

-- 운영자가 누구 경기든 바로 입력 (입력하면 바로 확정)
create or replace function public.admin_report_match(
  p_pw text, p_type text, p_a uuid[], p_b uuid[], p_sets jsonb, p_date date, p_official boolean default false
) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  n int := case when p_type = 'singles' then 1 when p_type = 'doubles' then 2 else 0 end;
  allp uuid[] := coalesce(p_a,'{}') || coalesce(p_b,'{}');
  s jsonb; x int; y int; sa int := 0; sb int := 0; clean jsonb := '[]'::jsonb; v uuid; e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if n = 0 then raise exception '경기 종류가 올바르지 않아요.'; end if;
  if coalesce(cardinality(p_a),0) <> n or coalesce(cardinality(p_b),0) <> n then
    raise exception '선수 수가 경기 종류와 맞지 않아요.';
  end if;
  if (select count(distinct u) from unnest(allp) u) <> cardinality(allp) then
    raise exception '같은 선수를 두 번 고를 수 없어요.';
  end if;
  if (select count(*) from players where id = any(allp)) <> cardinality(allp) then
    raise exception '등록되지 않은 선수가 있어요.';
  end if;
  if p_date is null or p_date > current_date + 1 or p_date < current_date - 365 then
    raise exception '경기 날짜를 확인해 주세요.';
  end if;
  if jsonb_typeof(p_sets) <> 'array' or jsonb_array_length(p_sets) not between 1 and 5 then
    raise exception '세트 스코어를 1~5세트로 입력해 주세요.';
  end if;
  for s in select value from jsonb_array_elements(p_sets) loop
    if jsonb_typeof(s) <> 'array' or jsonb_array_length(s) <> 2
       or jsonb_typeof(s->0) <> 'number' or jsonb_typeof(s->1) <> 'number' then
      raise exception '세트 스코어 형식이 올바르지 않아요.';
    end if;
    x := (s->>0)::numeric::int; y := (s->>1)::numeric::int;
    if x < 0 or y < 0 or x > 99 or y > 99 or (x = 0 and y = 0) then
      raise exception '세트 스코어를 확인해 주세요.';
    end if;
    if x > y then sa := sa + 1; elsif y > x then sb := sb + 1; end if;
    clean := clean || jsonb_build_array(jsonb_build_array(x, y));
  end loop;
  insert into matches(type, a, b, sets, winner, played_on, reported_by, is_official, status, confirmed_at)
  values (p_type, p_a, p_b, clean, case when sa > sb then 'A' when sb > sa then 'B' else 'D' end, p_date, null, coalesce(p_official,false), 'confirmed', now())
  returning id into v;
  return to_jsonb(v);
end $$;

create or replace function public.cancel_match(p_player uuid, p_pin text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _auth(p_player, p_pin); if e is not null then return e; end if;
  delete from matches where id = p_id and reported_by = p_player and status = 'pending';
  if not found then raise exception '취소할 수 없는 경기예요. (이미 확정됐거나 내가 올린 경기가 아니에요)'; end if;
  return null;
end $$;

-- 런닝 기록 올리기 / 지우기
create or replace function public.add_run(
  p_player uuid, p_pin text, p_date date, p_km numeric, p_sec int, p_memo text default null
) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid; m text := nullif(btrim(coalesce(p_memo,'')), ''); e jsonb;
begin
  e := _auth(p_player, p_pin); if e is not null then return e; end if;
  if not exists (select 1 from players where id = p_player and 'running' = any(sports)) then
    raise exception '런닝에 먼저 참가해 주세요.';
  end if;
  if p_date is null or p_date > current_date + 1 or p_date < current_date - 365 then
    raise exception '날짜를 확인해 주세요.';
  end if;
  if p_km is null or p_km <= 0 or p_km > 200 then raise exception '거리를 확인해 주세요. (0~200km)'; end if;
  if p_sec is null or p_sec <= 0 or p_sec > 86400 then raise exception '달린 시간을 확인해 주세요.'; end if;
  if p_sec / p_km < 100 or p_sec / p_km > 3600 then
    raise exception '페이스가 너무 빠르거나 느려요. 거리와 시간을 다시 확인해 주세요.';
  end if;
  if m is not null and char_length(m) > 60 then raise exception '메모는 60자까지 쓸 수 있어요.'; end if;
  insert into runs(player_id, run_date, distance_km, duration_sec, memo)
  values (p_player, p_date, round(p_km, 2), p_sec, m) returning id into v;
  return to_jsonb(v);
end $$;

create or replace function public.delete_run(p_player uuid, p_pin text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _auth(p_player, p_pin); if e is not null then return e; end if;
  delete from runs where id = p_id and player_id = p_player;
  if not found then raise exception '내 기록만 지울 수 있어요.'; end if;
  return null;
end $$;

-- ---------- 운영자 함수 ----------
create or replace function public.admin_login(p_pw text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  return 'true'::jsonb;
end $$;

create or replace function public.admin_confirm(p_pw text, p_ids uuid[]) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare c int; e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  update matches set status = 'confirmed', confirmed_at = now()
   where id = any(p_ids) and status = 'pending';
  get diagnostics c = row_count;
  return to_jsonb(c);
end $$;

create or replace function public.admin_unconfirm(p_pw text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  update matches set status = 'pending', confirmed_at = null where id = p_id;
  return null;
end $$;

create or replace function public.admin_delete_match(p_pw text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  delete from matches where id = p_id;
  return null;
end $$;

create or replace function public.admin_delete_run(p_pw text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  delete from runs where id = p_id;
  return null;
end $$;

create or replace function public.admin_settings(p_pw text, p_mode text, p_min int, p_mult numeric default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if p_mode not in ('winrate','elo') then raise exception '순위 기준이 올바르지 않아요.'; end if;
  update settings set ranking_mode = p_mode, min_games = greatest(0, least(50, coalesce(p_min,0))),
    official_mult = case when p_mult is null then official_mult else greatest(1, least(5, p_mult)) end
   where id = 1;
  return null;
end $$;

create or replace function public.admin_set_official(p_pw text, p_id uuid, p_val boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  update matches set is_official = coalesce(p_val,false) where id = p_id;
  return null;
end $$;

create or replace function public.admin_add_guest(p_pw text, p_name text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare n text := _clean_name(p_name); v uuid; e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if exists (select 1 from players where lower(name) = lower(n)) then
    raise exception '이미 있는 이름이에요.';
  end if;
  insert into players(name, guest) values (n, true) returning id into v;
  return to_jsonb(v);
end $$;

create or replace function public.admin_rename(p_pw text, p_id uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare n text := _clean_name(p_name); e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if exists (select 1 from players where lower(name) = lower(n) and id <> p_id) then
    raise exception '이미 있는 이름이에요.';
  end if;
  update players set name = n where id = p_id;
  return null;
end $$;

-- PIN을 새로 정해 주면 그 선수의 잠금도 함께 풀려요.
create or replace function public.admin_reset_pin(p_pw text, p_id uuid, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  perform _check_pin(p_pin);
  update players set pin_hash = crypt(p_pin, gen_salt('bf')), guest = false where id = p_id;
  perform _clear('p:' || p_id);
  return null;
end $$;

create or replace function public.admin_change_password(p_pw text, p_new text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if char_length(coalesce(p_new,'')) < 6 then raise exception '새 비밀번호는 6자 이상으로 정해 주세요.'; end if;
  update settings set admin_hash = crypt(p_new, gen_salt('bf')) where id = 1;
  return null;
end $$;

grant execute on function
  public.join_league(text,text,text[]), public.login(text,text), public.rename_me(uuid,text,text),
  public.add_sport(uuid,text,text),
  public.report_match(uuid,text,text,uuid[],uuid[],jsonb,date,boolean), public.cancel_match(uuid,text,uuid),
  public.add_run(uuid,text,date,numeric,int,text), public.delete_run(uuid,text,uuid),
  public.admin_report_match(text,text,uuid[],uuid[],jsonb,date,boolean),
  public.admin_login(text), public.admin_confirm(text,uuid[]), public.admin_unconfirm(text,uuid),
  public.admin_delete_match(text,uuid), public.admin_delete_run(text,uuid),
  public.admin_settings(text,text,int,numeric), public.admin_set_official(text,uuid,boolean), public.admin_add_guest(text,text),
  public.admin_rename(text,uuid,text), public.admin_reset_pin(text,uuid,text),
  public.admin_change_password(text,text)
to anon, authenticated;

-- ---------- 리그전 대진표 (운영자가 공유, 누구나 읽기) ----------
create table if not exists public.brackets (
  id          uuid primary key default gen_random_uuid(),
  title       text not null check (char_length(title) between 1 and 60),
  data        jsonb not null,
  created_at  timestamptz not null default now()
);
alter table public.brackets enable row level security;
revoke all on public.brackets from anon, authenticated;
grant select on public.brackets to anon, authenticated;
drop policy if exists "brackets are public" on public.brackets;
create policy "brackets are public" on public.brackets for select using (true);

create or replace function public.admin_save_bracket(p_pw text, p_title text, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb; v uuid;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if jsonb_typeof(p_data) <> 'object' or jsonb_typeof(p_data->'rounds') <> 'array' or jsonb_typeof(p_data->'people') <> 'array' then
    raise exception '대진표 형식이 올바르지 않아요.';
  end if;
  if octet_length(p_data::text) > 200000 then raise exception '대진표가 너무 커요.'; end if;
  insert into brackets(title, data) values (left(coalesce(nullif(trim(p_title),''),'리그전 대진표'), 60), p_data) returning id into v;
  -- 최근 30개만 남김
  delete from brackets where id in (select id from brackets order by created_at desc offset 30);
  return to_jsonb(v);
end $$;

create or replace function public.admin_delete_bracket(p_pw text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  delete from brackets where id = p_id;
  return null;
end $$;

revoke all on function public.admin_save_bracket(text,text,jsonb), public.admin_delete_bracket(text,uuid) from public;
grant execute on function public.admin_save_bracket(text,text,jsonb), public.admin_delete_bracket(text,uuid) to anon, authenticated;

-- ---------- 운영자 비밀번호 (처음 설치할 때 꼭 바꾸세요!) ----------
-- 이미 설정이 있으면 아무것도 바뀌지 않아요.
insert into public.settings (id, admin_hash)
values (1, extensions.crypt('여기에_운영자_비밀번호', extensions.gen_salt('bf')))
on conflict (id) do nothing;

-- 운영자 비밀번호가 잠겼을 때 바로 풀려면 SQL Editor에서:
--   delete from public.auth_fails where key = 'admin';
