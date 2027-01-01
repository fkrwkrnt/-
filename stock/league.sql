-- 우리끼리 투자 리그 (테니스 리그와 같은 Supabase 프로젝트, sl_ 접두사)
-- 운영자 비밀번호는 테니스 리그와 같은 _admin() 을 씁니다.

create table if not exists public.sl_members(
  id uuid primary key default gen_random_uuid(),
  login text not null unique check (login ~ '^[a-z0-9_]{2,20}$'),
  name text not null check (char_length(name) between 1 and 12),
  created_at timestamptz not null default now(),
  kicked boolean not null default false
);
create table if not exists public.sl_seasons(
  no int primary key,
  started_at timestamptz not null default now(),
  ended_at timestamptz
);
create table if not exists public.sl_entries(
  season int not null references public.sl_seasons(no),
  member uuid not null references public.sl_members(id),
  principal int not null check (principal in (500000, 1000000)),
  joined_at timestamptz not null default now(),
  primary key (season, member)
);
create table if not exists public.sl_trades(
  id uuid primary key default gen_random_uuid(),
  season int not null references public.sl_seasons(no),
  member uuid not null references public.sl_members(id),
  asset text not null check (asset in ('kr','us','coin','gold')),
  code text not null check (char_length(code) between 1 and 30),
  name text not null check (char_length(name) between 1 and 60),
  side text not null check (side in ('buy','sell','start')),
  qty numeric not null check (qty > 0),
  price numeric not null check (price > 0),
  fx numeric check (fx is null or fx > 0),
  traded_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  edited boolean not null default false,
  deleted boolean not null default false,
  by_admin boolean not null default false
);
create index if not exists sl_trades_season on public.sl_trades(season, member);
create table if not exists public.sl_trade_log(
  id bigserial primary key,
  trade_id uuid not null,
  member uuid not null,
  action text not null,
  data jsonb not null,
  by_admin boolean not null default false,
  at timestamptz not null default now()
);
create table if not exists public.sl_confirms(
  id bigserial primary key,
  season int not null references public.sl_seasons(no),
  round int not null,
  confirmed_at timestamptz not null default now(),
  is_final boolean not null default false,
  prices jsonb not null,
  results jsonb not null,
  awards jsonb not null,
  unique (season, round)
);
create table if not exists public.sl_visits(
  member uuid not null,
  at timestamptz not null default now()
);
create index if not exists sl_visits_m on public.sl_visits(member, at);

alter table public.sl_members enable row level security;
alter table public.sl_seasons enable row level security;
alter table public.sl_entries enable row level security;
alter table public.sl_trades enable row level security;
alter table public.sl_trade_log enable row level security;
alter table public.sl_confirms enable row level security;
alter table public.sl_visits enable row level security;
drop policy if exists sl_members_r on public.sl_members;
create policy sl_members_r on public.sl_members for select using (true);
drop policy if exists sl_seasons_r on public.sl_seasons;
create policy sl_seasons_r on public.sl_seasons for select using (true);
drop policy if exists sl_entries_r on public.sl_entries;
create policy sl_entries_r on public.sl_entries for select using (true);
drop policy if exists sl_trades_r on public.sl_trades;
create policy sl_trades_r on public.sl_trades for select using (true);
drop policy if exists sl_trade_log_r on public.sl_trade_log;
create policy sl_trade_log_r on public.sl_trade_log for select using (true);
drop policy if exists sl_confirms_r on public.sl_confirms;
create policy sl_confirms_r on public.sl_confirms for select using (true);
-- sl_visits: 공개 읽기 없음 (방문 횟수는 공개하지 않음)
grant select on public.sl_members, public.sl_seasons, public.sl_entries, public.sl_trades,
  public.sl_trade_log, public.sl_confirms to anon, authenticated;

-- 시세 함수가 읽는 현재 시즌 보유 종목 목록
create or replace view public.sl_symbols with (security_invoker = true) as
  select distinct t.asset, t.code from public.sl_trades t
  join public.sl_seasons s on s.no = t.season
  where s.ended_at is null and not t.deleted;
grant select on public.sl_symbols to anon, authenticated;

-- ---------- 내부 도우미 ----------
create or replace function public._sl_member(p_login text) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  select id into v from sl_members where login = lower(btrim(coalesce(p_login,''))) and not kicked;
  if v is null then raise exception '아이디를 찾을 수 없어요. 다시 로그인해 주세요.'; end if;
  return v;
end $$;

create or replace function public._sl_active() returns int
language sql stable security definer set search_path = public as $$
  select no from sl_seasons where ended_at is null order by no desc limit 1
$$;

-- 거래 한 건 저장 (새로 쓰기/고치기 공통)
create or replace function public._sl_save(p_member uuid, p_id uuid, p_t jsonb, p_admin boolean)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  s int := _sl_active();
  st timestamptz;
  old sl_trades;
  a text := p_t->>'asset';
  sd text := coalesce(p_t->>'side','');
  q numeric; pr numeric; f numeric; ta timestamptz;
  nid uuid;
begin
  if p_id is not null then
    select * into old from sl_trades where id = p_id and member = p_member and not deleted;
    if old.id is null then raise exception '거래를 찾을 수 없어요.'; end if;
    s := old.season;
    if exists (select 1 from sl_seasons where no = s and ended_at is not null) and not p_admin then
      raise exception '끝난 시즌 거래는 고칠 수 없어요.';
    end if;
  end if;
  if s is null then raise exception '지금은 시즌 휴식기라 거래를 입력할 수 없어요.'; end if;
  if not exists (select 1 from sl_entries where season = s and member = p_member) then
    raise exception '먼저 이번 시즌에 참가해 주세요.';
  end if;
  select started_at into st from sl_seasons where no = s;

  begin
    q := (p_t->>'qty')::numeric; pr := (p_t->>'price')::numeric;
    f := nullif(p_t->>'fx','')::numeric; ta := (p_t->>'traded_at')::timestamptz;
  exception when others then raise exception '입력값을 확인해 주세요.';
  end;
  if q is null or q <= 0 or q > 1e12 then raise exception '수량을 확인해 주세요.'; end if;
  if scale(q) > 8 then raise exception '수량은 소수 8자리까지 넣을 수 있어요.'; end if;

  if old.id is not null and old.side = 'start' and not p_admin then
    -- 시작 포지션은 수량만 고칠 수 있어요
    update sl_trades set qty = q, updated_at = now(), edited = true where id = old.id;
    insert into sl_trade_log(trade_id, member, action, data, by_admin)
      values (old.id, p_member, 'edit', jsonb_build_object('before', to_jsonb(old), 'qty', q), p_admin);
    return old.id;
  end if;

  if a not in ('kr','us','coin','gold') then raise exception '자산 종류를 골라 주세요.'; end if;
  if sd not in ('buy','sell') and not (p_admin and sd = 'start') then raise exception '매수/매도를 골라 주세요.'; end if;
  if pr is null or pr <= 0 or pr > 1e13 then raise exception '체결가를 확인해 주세요.'; end if;
  if a = 'us' and (f is null or f < 100 or f > 10000) then raise exception '환율을 확인해 주세요.'; end if;
  if a <> 'us' then f := null; end if;
  if a = 'kr' and q <> trunc(q) then raise exception '국내 주식 수량은 정수로 넣어 주세요.'; end if;
  if ta is null or ta > now() + interval '10 minutes' then raise exception '체결 일시를 확인해 주세요.'; end if;
  if ta < st - interval '1 minute' and sd <> 'start' then raise exception '시즌 시작 전 거래는 넣을 수 없어요. 이미 들고 있던 종목은 시작 포지션으로 넣어요.'; end if;
  if char_length(coalesce(p_t->>'code','')) not between 1 and 30 or char_length(coalesce(p_t->>'name','')) not between 1 and 60 then
    raise exception '종목을 다시 골라 주세요.';
  end if;

  if old.id is null then
    insert into sl_trades(season, member, asset, code, name, side, qty, price, fx, traded_at, by_admin)
      values (s, p_member, a, p_t->>'code', p_t->>'name', sd, q, pr, f, ta, p_admin) returning id into nid;
    insert into sl_trade_log(trade_id, member, action, data, by_admin)
      select nid, p_member, 'create', to_jsonb(t), p_admin from sl_trades t where t.id = nid;
    return nid;
  else
    update sl_trades set asset = a, code = p_t->>'code', name = p_t->>'name', side = sd, qty = q,
      price = pr, fx = f, traded_at = ta, updated_at = now(), edited = true, by_admin = by_admin or p_admin
      where id = old.id;
    insert into sl_trade_log(trade_id, member, action, data, by_admin)
      select old.id, p_member, 'edit', jsonb_build_object('before', to_jsonb(old), 'after', to_jsonb(t)), p_admin
      from sl_trades t where t.id = old.id;
    return old.id;
  end if;
end $$;

create or replace function public._sl_delete(p_member uuid, p_id uuid, p_admin boolean) returns void
language plpgsql security definer set search_path = public as $$
declare old sl_trades;
begin
  select * into old from sl_trades where id = p_id and member = p_member and not deleted;
  if old.id is null then raise exception '거래를 찾을 수 없어요.'; end if;
  if exists (select 1 from sl_seasons where no = old.season and ended_at is not null) and not p_admin then
    raise exception '끝난 시즌 거래는 지울 수 없어요.';
  end if;
  update sl_trades set deleted = true, updated_at = now() where id = p_id;
  insert into sl_trade_log(trade_id, member, action, data, by_admin)
    values (p_id, p_member, 'delete', to_jsonb(old), p_admin);
end $$;

revoke all on function public._sl_member(text), public._sl_active(), public._sl_save(uuid,uuid,jsonb,boolean),
  public._sl_delete(uuid,uuid,boolean) from public, anon, authenticated;

-- ---------- 멤버 함수 ----------
create or replace function public.sl_join(p_name text, p_login text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n text := btrim(coalesce(p_name,'')); l text := lower(btrim(coalesce(p_login,''))); v uuid;
begin
  if char_length(n) < 1 or char_length(n) > 12 then raise exception '이름은 1~12자로 넣어 주세요.'; end if;
  if l !~ '^[a-z0-9_]{2,20}$' then raise exception '아이디는 영문 소문자·숫자·밑줄 2~20자예요.'; end if;
  if exists (select 1 from sl_members where login = l) then raise exception '이미 있는 아이디예요. 로그인 탭에서 들어와 주세요.'; end if;
  if (select count(*) from sl_members) >= 200 then raise exception '멤버가 너무 많아요.'; end if;
  insert into sl_members(login, name) values (l, n) returning id into v;
  return jsonb_build_object('id', v, 'login', l, 'name', n);
end $$;

create or replace function public.sl_login(p_login text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m sl_members;
begin
  select * into m from sl_members where login = lower(btrim(coalesce(p_login,'')));
  if m.id is null then raise exception '없는 아이디예요. 처음이면 ''처음 참가''에서 만들어 주세요.'; end if;
  if m.kicked then raise exception '이 아이디는 지금 쓸 수 없어요. 운영자에게 물어봐 주세요.'; end if;
  return jsonb_build_object('id', m.id, 'login', m.login, 'name', m.name);
end $$;

create or replace function public.sl_visit(p_login text) returns void
language plpgsql security definer set search_path = public as $$
declare m uuid;
begin
  select id into m from sl_members where login = lower(btrim(coalesce(p_login,''))) and not kicked;
  if m is null then return; end if;
  if not exists (select 1 from sl_visits where member = m and at > now() - interval '1 minute') then
    insert into sl_visits(member) values (m);
  end if;
end $$;

-- 시즌 참가: 원금 + 시작 포지션 [{asset,code,name,qty,price,fx}]
create or replace function public.sl_enter(p_login text, p_principal int, p_starts jsonb default '[]')
returns void
language plpgsql security definer set search_path = public as $$
declare m uuid := _sl_member(p_login); s int := _sl_active(); x jsonb;
begin
  if s is null then raise exception '지금은 시즌 휴식기예요.'; end if;
  if p_principal not in (500000, 1000000) then raise exception '원금은 50만원이나 100만원이에요.'; end if;
  if exists (select 1 from sl_entries where season = s and member = m) then raise exception '이미 참가했어요.'; end if;
  if jsonb_typeof(coalesce(p_starts,'[]')) <> 'array' or jsonb_array_length(coalesce(p_starts,'[]')) > 30 then
    raise exception '시작 포지션을 확인해 주세요.';
  end if;
  insert into sl_entries(season, member, principal) values (s, m, p_principal);
  for x in select * from jsonb_array_elements(coalesce(p_starts,'[]')) loop
    perform _sl_save(m, null, x || jsonb_build_object('side','start','traded_at', now()), true);
  end loop;
  update sl_trades set by_admin = false where member = m and season = s and side = 'start';
  update sl_trade_log set by_admin = false where member = m and action = 'create'
    and trade_id in (select id from sl_trades where member = m and season = s and side = 'start');
end $$;

create or replace function public.sl_trade_save(p_login text, p_id uuid, p_t jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
begin
  return _sl_save(_sl_member(p_login), p_id, p_t, false);
end $$;

create or replace function public.sl_trade_delete(p_login text, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _sl_delete(_sl_member(p_login), p_id, false);
end $$;

-- ---------- 운영자 함수 ----------
create or replace function public.sl_admin_check(p_pw text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.sl_admin_trade_save(p_pw text, p_member uuid, p_id uuid, p_t jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  return jsonb_build_object('id', _sl_save(p_member, p_id, p_t, true));
end $$;

create or replace function public.sl_admin_trade_delete(p_pw text, p_member uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  perform _sl_delete(p_member, p_id, true);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.sl_admin_kick(p_pw text, p_member uuid, p_val boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  update sl_members set kicked = coalesce(p_val, true) where id = p_member;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.sl_admin_season_start(p_pw text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb; n int;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if _sl_active() is not null then return jsonb_build_object('error','이미 진행 중인 시즌이 있어요.'); end if;
  select coalesce(max(no),0) + 1 into n from sl_seasons;
  insert into sl_seasons(no) values (n);
  return jsonb_build_object('season', n);
end $$;

-- 주간 확정 / 시즌 종료. 순위·상은 화면에서 계산해 보내고, 최다방문 상은 여기서 셉니다.
create or replace function public.sl_admin_confirm(p_pw text, p_season int, p_final boolean,
  p_prices jsonb, p_results jsonb, p_awards jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb; r int; since timestamptz; vis jsonb; mx int; aw jsonb := coalesce(p_awards,'{}');
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if p_season is distinct from _sl_active() then return jsonb_build_object('error','진행 중인 시즌이 아니에요. 새로고침해 주세요.'); end if;
  if jsonb_typeof(p_results) <> 'array' or jsonb_typeof(p_prices) <> 'object' or jsonb_typeof(aw) <> 'object' then
    return jsonb_build_object('error','확정 데이터가 올바르지 않아요.');
  end if;
  if octet_length(p_results::text) + octet_length(p_prices::text) > 400000 then
    return jsonb_build_object('error','확정 데이터가 너무 커요.');
  end if;
  select coalesce(max(round),0) + 1 into r from sl_confirms where season = p_season;
  select coalesce(max(confirmed_at), (select started_at from sl_seasons where no = p_season)) into since
    from sl_confirms where season = p_season;
  -- 최다방문: 이번 기간 방문 수가 가장 많은 참가자 (모두 같으면 없음)
  with v as (
    select x->>'member' as member,
      (select count(*) from sl_visits w where w.member = (x->>'member')::uuid and w.at > since) as n
    from jsonb_array_elements(p_results) x
  )
  select max(n), jsonb_agg(member) filter (where n = (select max(n) from v)) into mx, vis from v;
  if mx is not null and mx > 0 and (select count(distinct n) from (
      select (select count(*) from sl_visits w where w.member = (x->>'member')::uuid and w.at > since) n
      from jsonb_array_elements(p_results) x) z) > 1 then
    aw := aw || jsonb_build_object('visit', vis);
  end if;
  insert into sl_confirms(season, round, is_final, prices, results, awards)
    values (p_season, r, coalesce(p_final,false), p_prices, p_results, aw);
  if p_final then update sl_seasons set ended_at = now() where no = p_season; end if;
  return jsonb_build_object('round', r);
end $$;

grant execute on function public.sl_join(text,text), public.sl_login(text), public.sl_visit(text),
  public.sl_enter(text,int,jsonb), public.sl_trade_save(text,uuid,jsonb), public.sl_trade_delete(text,uuid),
  public.sl_admin_check(text), public.sl_admin_trade_save(text,uuid,uuid,jsonb),
  public.sl_admin_trade_delete(text,uuid,uuid), public.sl_admin_kick(text,uuid,boolean),
  public.sl_admin_season_start(text), public.sl_admin_confirm(text,int,boolean,jsonb,jsonb,jsonb)
  to anon, authenticated;

-- 운영자: 멤버 이름 수정 / 멤버와 그 기록 모두 삭제 (이미 확정된 회차 결과는 그대로 남음)
create or replace function public.sl_admin_rename(p_pw text, p_member uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb; n text := btrim(coalesce(p_name,''));
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if char_length(n) < 1 or char_length(n) > 12 then return jsonb_build_object('error','이름은 1~12자로 넣어 주세요.'); end if;
  update sl_members set name = n where id = p_member;
  if not found then return jsonb_build_object('error','없는 멤버예요.'); end if;
  return jsonb_build_object('ok', true, 'name', n);
end $$;

create or replace function public.sl_admin_delete_member(p_pw text, p_member uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb; t int;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  if not exists (select 1 from sl_members where id = p_member) then return jsonb_build_object('error','이미 삭제된 멤버예요.'); end if;
  delete from sl_trade_log where member = p_member;
  delete from sl_visits where member = p_member;
  delete from sl_trades where member = p_member; get diagnostics t = row_count;
  delete from sl_entries where member = p_member;
  delete from sl_members where id = p_member;
  return jsonb_build_object('ok', true, 'trades', t);
end $$;

grant execute on function public.sl_admin_rename(text,uuid,text), public.sl_admin_delete_member(text,uuid) to anon, authenticated;

-- 커피 추첨: 2등 커피를 살 사람을 3~6등 중에서 뽑기 (공 1·2·4·5개, 꼴등 제외). 회차마다 한 번만 뽑고 저장
create table if not exists public.sl_coffee(
  confirm_id bigint primary key references public.sl_confirms(id),
  balls jsonb not null,
  pick int not null,
  member uuid not null,
  name text not null,
  drawn_at timestamptz not null default now()
);
alter table public.sl_coffee enable row level security;
drop policy if exists sl_coffee_r on public.sl_coffee;
create policy sl_coffee_r on public.sl_coffee for select using (true);
grant select on public.sl_coffee to anon, authenticated;

create or replace function public.sl_admin_coffee(p_pw text, p_confirm bigint) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb; res jsonb; b jsonb; n int; k int; w jsonb; c sl_coffee;
begin
  e := _admin(p_pw); if e is not null then return e; end if;
  select results into res from sl_confirms where id = p_confirm for update;
  if res is null then return jsonb_build_object('error','확정된 회차를 찾을 수 없어요.'); end if;
  select * into c from sl_coffee where confirm_id = p_confirm;
  if c.confirm_id is not null then return to_jsonb(c); end if;
  if not exists (select 1 from jsonb_array_elements(res) x where (x->>'rank')::int = 2) then
    return jsonb_build_object('error','공동 1등이라 2등이 없어요. 이번 회차는 추첨하지 않아요.');
  end if;
  select jsonb_agg(jsonb_build_object('member', x->>'member', 'name', x->>'name', 'rank', (x->>'rank')::int)
           order by (x->>'rank')::int, x->>'name', g)
    into b
    from jsonb_array_elements(res) x,
      generate_series(1, case (x->>'rank')::int when 3 then 1 when 4 then 2 when 5 then 4 when 6 then 5 else 0 end) g
    where (x->>'rank')::int < (select max((y->>'rank')::int) from jsonb_array_elements(res) y);
  n := coalesce(jsonb_array_length(b), 0);
  if n = 0 then return jsonb_build_object('error','꼴등을 빼고 3등이 있어야 추첨할 수 있어요 (4명 이상).'); end if;
  k := floor(random() * n)::int; w := b->k;
  insert into sl_coffee(confirm_id, balls, pick, member, name)
    values (p_confirm, b, k, (w->>'member')::uuid, w->>'name') returning * into c;
  return to_jsonb(c);
end $$;
grant execute on function public.sl_admin_coffee(text,bigint) to anon, authenticated;
