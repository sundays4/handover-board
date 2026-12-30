-- ============================================================
-- 引継ボード 共有ウェブアプリ用スキーマ
-- Supabase ダッシュボード > SQL Editor に貼って実行してください。
-- レストラン予約台帳と同じ Supabase プロジェクトに追加する前提です。
-- テーブル名は handover_ 始まりで、予約台帳のテーブルとは衝突しません。
-- 何度実行しても安全な形（idempotent）にしています。
-- ============================================================

create extension if not exists pgcrypto;

-- 宛先（早番／中番／…／ルール／全員）。「ルール」は固定で削除不可（is_fixed）。
create table if not exists public.handover_destinations (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort_order integer not null default 0,
  is_fixed boolean not null default false,
  created_at timestamptz not null default now()
);

-- ルールの項目（分類）。削除すると、その項目のルールは未分類に戻ります。
create table if not exists public.handover_rule_categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  created_at timestamptz not null default now()
);

-- 月間表（定例）。当日に宛先「全員」のカードとしてボードへ出ます。
create table if not exists public.handover_recurring (
  id uuid primary key default gen_random_uuid(),
  category text not null default '',
  content text not null,
  priority text not null default 'normal' check (priority in ('normal','urgent')),
  author text not null default '定例',
  assignee text not null default '',
  recurrence text not null check (recurrence in ('daily','weekly','monthly')),
  weekday integer check (weekday is null or (weekday >= 0 and weekday <= 6)), -- 0=日曜 … 6=土曜
  day_of_month integer check (day_of_month is null or (day_of_month >= 1 and day_of_month <= 31)),
  active boolean not null default true,
  last_generated_on date,
  version integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- カード（引き継ぎ／完了／ルール）。
-- status: new=追加分 / todo=未対応 / doing=対応中 / done=完了 / rule=ルール一覧の項目
-- 写真は最大3枚。v1.1からは Storage バケット handover-photos のパスを photos(jsonb 配列) に入れます（旧data URLも表示可）。
create table if not exists public.handover_cards (
  id uuid primary key default gen_random_uuid(),
  category text not null default '',
  destination text not null default '全員',
  content text not null,
  priority text not null default 'normal' check (priority in ('normal','urgent')),
  author text not null default '',
  assignee text not null default '',
  deadline date,
  status text not null default 'new' check (status in ('new','todo','doing','done','rule')),
  photos jsonb not null default '[]'::jsonb,
  rule_category_id uuid references public.handover_rule_categories(id) on delete set null,
  recurring_id uuid references public.handover_recurring(id) on delete set null,
  generated_on date,
  version integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists handover_cards_status_idx on public.handover_cards (status, created_at desc);
-- 定例カードは「定例×日付」で1枚だけ（同時ログインでも重複作成しない）
create unique index if not exists handover_cards_recurring_day_idx
  on public.handover_cards (recurring_id, generated_on)
  where recurring_id is not null and generated_on is not null;

-- 変更履歴（追加／編集／移動／削除／写真）。自動削除はしません。
create table if not exists public.handover_history (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  action text not null default '',
  summary text not null,
  card_id uuid
);
create index if not exists handover_history_created_idx on public.handover_history (created_at desc);

-- ------------------------------------------------------------
-- 初期データ
-- ------------------------------------------------------------
-- 宛先（既にあれば何もしない）
insert into public.handover_destinations (name, sort_order, is_fixed) values
  ('早番', 1, false),
  ('中番', 2, false),
  ('遅番', 3, false),
  ('日勤', 4, false),
  ('夜勤', 5, false),
  ('レストラン', 6, false),
  ('ルール', 7, true),
  ('全員', 8, false)
on conflict (name) do nothing;

-- 定例の初期登録（テーブルが空のときだけ。塩素補充=毎週水曜・日曜、神棚の清掃=毎月1日・15日）
insert into public.handover_recurring (category, content, priority, author, assignee, recurrence, weekday, day_of_month)
select v.category, v.content, 'normal', '定例', '', v.recurrence, v.weekday, v.day_of_month
from (values
  ('設備', '塩素補充',   'weekly',  3, null::integer),
  ('設備', '塩素補充',   'weekly',  0, null::integer),
  ('清掃', '神棚の清掃', 'monthly', null::integer, 1),
  ('清掃', '神棚の清掃', 'monthly', null::integer, 15)
) as v(category, content, recurrence, weekday, day_of_month)
where not exists (select 1 from public.handover_recurring);

-- ------------------------------------------------------------
-- RLS：ログイン済み（authenticated）だけ読み書き可。
-- 未ログイン（anon）には何も許可しない。
-- ------------------------------------------------------------
alter table public.handover_destinations    enable row level security;
alter table public.handover_rule_categories enable row level security;
alter table public.handover_recurring       enable row level security;
alter table public.handover_cards           enable row level security;
alter table public.handover_history         enable row level security;

drop policy if exists "authenticated all" on public.handover_destinations;
drop policy if exists "authenticated all" on public.handover_rule_categories;
drop policy if exists "authenticated all" on public.handover_recurring;
drop policy if exists "authenticated all" on public.handover_cards;
drop policy if exists "authenticated all" on public.handover_history;

create policy "authenticated all" on public.handover_destinations
  for all to authenticated using (true) with check (true);
create policy "authenticated all" on public.handover_rule_categories
  for all to authenticated using (true) with check (true);
create policy "authenticated all" on public.handover_recurring
  for all to authenticated using (true) with check (true);
create policy "authenticated all" on public.handover_cards
  for all to authenticated using (true) with check (true);
create policy "authenticated all" on public.handover_history
  for all to authenticated using (true) with check (true);

-- Data API経由のアクセス権（authenticatedのみ。anonには付けない）
grant select, insert, update, delete on public.handover_destinations    to authenticated;
grant select, insert, update, delete on public.handover_rule_categories to authenticated;
grant select, insert, update, delete on public.handover_recurring       to authenticated;
grant select, insert, update, delete on public.handover_cards           to authenticated;
grant select, insert, update, delete on public.handover_history         to authenticated;

-- ============================================================
-- v1.1 追加分（2026-12-27）
-- 写真Storage／リアルタイム反映／定例の自動生成（pg_cron）
-- 既存テーブル・既存データ（reservations等）には触れません。
-- ============================================================

-- ------------------------------------------------------------
-- 写真用 private バケット（ログイン済みだけ読み書き可）
-- photos(jsonb) には Storage のパス（例 cards/xxxx.jpg）を入れます。
-- 旧形式（data URL）も画面側でそのまま表示できます。
-- ------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('handover-photos', 'handover-photos', false)
on conflict (id) do update set public = false;

drop policy if exists "handover photos select" on storage.objects;
drop policy if exists "handover photos insert" on storage.objects;
drop policy if exists "handover photos update" on storage.objects;
drop policy if exists "handover photos delete" on storage.objects;

create policy "handover photos select" on storage.objects
  for select to authenticated using (bucket_id = 'handover-photos');
create policy "handover photos insert" on storage.objects
  for insert to authenticated with check (bucket_id = 'handover-photos');
create policy "handover photos update" on storage.objects
  for update to authenticated using (bucket_id = 'handover-photos')
  with check (bucket_id = 'handover-photos');
create policy "handover photos delete" on storage.objects
  for delete to authenticated using (bucket_id = 'handover-photos');

-- ------------------------------------------------------------
-- リアルタイム反映：handover_* 5テーブルを publication に追加
-- （既に追加済みのテーブルは飛ばします）
-- ------------------------------------------------------------
do $$
declare
  t text;
begin
  foreach t in array array[
    'handover_cards','handover_destinations','handover_rule_categories',
    'handover_recurring','handover_history'
  ] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
exception when others then
  raise notice 'realtime publication への追加をスキップしました: %', sqlerrm;
end $$;

-- ------------------------------------------------------------
-- 定例カードの自動生成（毎日 0:05 JST = UTC 15:05）
-- 誰もアプリを開いていなくてもボードへ出ます。
-- 画面側の当日生成は保険として残してあります（二重にはなりません）。
-- ------------------------------------------------------------
create or replace function public.handover_generate_recurring()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  today_jst date := (now() at time zone 'Asia/Tokyo')::date;
  rec record;
  new_id uuid;
begin
  for rec in
    select * from public.handover_recurring
    where active
      and (last_generated_on is null or last_generated_on <> today_jst)
      and (
        recurrence = 'daily'
        or (recurrence = 'weekly'  and weekday = extract(dow from today_jst)::integer)
        or (recurrence = 'monthly' and day_of_month = extract(day from today_jst)::integer)
      )
  loop
    if not exists (
      select 1 from public.handover_cards
      where recurring_id = rec.id and generated_on = today_jst
    ) then
      insert into public.handover_cards
        (category, destination, content, priority, author, assignee, deadline,
         status, photos, recurring_id, generated_on)
      values
        (rec.category, '全員', rec.content, rec.priority, rec.author, rec.assignee,
         today_jst, 'new', '[]'::jsonb, rec.id, today_jst)
      returning id into new_id;
      insert into public.handover_history (action, summary, card_id)
      values ('定例', '定例「' || rec.content || '」がボードに出ました', new_id);
    end if;
    update public.handover_recurring
       set last_generated_on = today_jst, updated_at = now(), version = version + 1
     where id = rec.id;
  end loop;
end;
$$;

-- pg_cron が使える環境だけジョブ登録（使えなくてもSQL全体は失敗しません）
do $$
begin
  create extension if not exists pg_cron;
  -- 同名ジョブがあれば作り直す
  if exists (select 1 from cron.job where jobname = 'handover-recurring-daily') then
    perform cron.unschedule('handover-recurring-daily');
  end if;
  perform cron.schedule(
    'handover-recurring-daily',
    '5 15 * * *',  -- UTC 15:05 = JST 0:05
    $job$select public.handover_generate_recurring()$job$
  );
exception when others then
  raise notice 'pg_cron の設定をスキップしました（定例はアプリを開いたときに生成されます）: %', sqlerrm;
end $$;

-- ============================================================
-- v1.4 追加分（2026-12-27）
-- 自動バックアップ用スナップショット（毎日1回・直近30日分）
-- 既存テーブル・既存データには触れません。
-- ============================================================
create table if not exists public.handover_snapshots (
  id uuid primary key default gen_random_uuid(),
  taken_on date not null unique,
  data jsonb not null,
  created_at timestamptz not null default now()
);

alter table public.handover_snapshots enable row level security;

drop policy if exists "authenticated all" on public.handover_snapshots;
create policy "authenticated all" on public.handover_snapshots
  for all to authenticated using (true) with check (true);

grant select, insert, update, delete on public.handover_snapshots to authenticated;

-- ============================================================
-- v1.6 追加分（2026-12-27）
-- 定型文を全スタッフ共有で保存（追加・変更・削除・並び替え）
-- 既存テーブル・既存データには触れません。
-- ============================================================
create table if not exists public.handover_templates (
  id uuid primary key default gen_random_uuid(),
  text text not null unique,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 初期6個（テーブルが空のときだけ投入。全部削除した後は再投入されません）
insert into public.handover_templates (text, sort_order)
select v.text, v.sort_order
from (values
  ('○○号室 ○時チェックアウト', 1),
  ('○○様 ○時に来館予定', 2),
  ('要確認：', 3),
  ('対応済み、様子見', 4),
  ('業者連絡済み、返答待ち', 5),
  ('忘れ物：○○（フロントで保管）', 6)
) as v(text, sort_order)
where not exists (select 1 from public.handover_templates)
on conflict (text) do nothing;

alter table public.handover_templates enable row level security;

drop policy if exists "authenticated all" on public.handover_templates;
create policy "authenticated all" on public.handover_templates
  for all to authenticated using (true) with check (true);

grant select, insert, update, delete on public.handover_templates to authenticated;

-- リアルタイム反映：定型文も publication に追加（既に追加済みなら飛ばす）
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public' and tablename = 'handover_templates'
  ) then
    execute 'alter publication supabase_realtime add table public.handover_templates';
  end if;
exception when others then
  raise notice 'realtime publication への定型文追加をスキップしました: %', sqlerrm;
end $$;

-- ============================================================
-- v1.7 追加分（2026-12-27）宛先のドラッグ並び替え
-- sort_order 列は初期スキーマからありますが、念のため追加と
-- 未設定（0や重複）の行への現在順での初期値投入を行います。冪等です。
-- ============================================================
alter table public.handover_destinations
  add column if not exists sort_order integer not null default 0;

with ranked as (
  select id, row_number() over (order by sort_order, created_at, name) as rn
  from public.handover_destinations
)
update public.handover_destinations d
   set sort_order = ranked.rn
  from ranked
 where d.id = ranked.id
   and d.sort_order is distinct from ranked.rn;

-- ============================================================
-- v2.0 追加分（2026-12-27）
-- スタッフ一覧（自分選択・各人のページ）を全スタッフ共有で保存。
-- 簡易TODOは個人用で各端末の localStorage に保存するため、テーブルは作りません。
-- 既存テーブル・既存データには触れません。
-- ============================================================
create table if not exists public.handover_staff (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

-- 初期16名（テーブルが空のときだけ投入。全部削除した後は再投入されません）
insert into public.handover_staff (name, sort_order)
select v.name, v.sort_order
from (values
  ('川口', 1), ('村中', 2), ('林', 3), ('藤井', 4),
  ('作下', 5), ('戸田', 6), ('大野', 7), ('内野', 8),
  ('福山', 9), ('栗原', 10), ('芳', 11), ('米山', 12),
  ('宝村', 13), ('村山', 14), ('立山', 15), ('松元', 16)
) as v(name, sort_order)
where not exists (select 1 from public.handover_staff)
on conflict (name) do nothing;

alter table public.handover_staff enable row level security;

drop policy if exists "authenticated all" on public.handover_staff;
create policy "authenticated all" on public.handover_staff
  for all to authenticated using (true) with check (true);

grant select, insert, update, delete on public.handover_staff to authenticated;

-- リアルタイム反映：スタッフも publication に追加（既に追加済みなら飛ばす）
do $$
declare
  t text;
begin
  foreach t in array array['handover_staff'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
exception when others then
  raise notice 'realtime publication へのスタッフ追加をスキップしました: %', sqlerrm;
end $$;

-- ============================================================
-- v2.1 追加分（2026-12-27）
-- 変更履歴を3日で自動削除（サーバー側 pg_cron、毎日0:10 JST）。
-- アプリを開いたときの画面側削除と二重化しています。
-- 完了カードのアーカイブ（完了から3日）は画面側の表示判定のみで、
-- データは消しません（検索と「アーカイブも表示」で見られます）。
-- 既存テーブル・既存データ（履歴の3日より古い分を除く）には触れません。
-- ============================================================
create or replace function public.handover_prune_history()
returns void
language sql
security definer
set search_path = public
as $$
  delete from public.handover_history
   where created_at < now() - interval '3 days';
$$;

-- pg_cron が使える環境だけジョブ登録（使えなくてもSQL全体は失敗しません。
-- その場合もアプリを開いたときに画面側で3日より古い履歴を削除します）
do $$
begin
  create extension if not exists pg_cron;
  -- 同名ジョブがあれば作り直す
  if exists (select 1 from cron.job where jobname = 'handover-history-prune-daily') then
    perform cron.unschedule('handover-history-prune-daily');
  end if;
  perform cron.schedule(
    'handover-history-prune-daily',
    '10 15 * * *',  -- UTC 15:10 = JST 0:10
    $job$select public.handover_prune_history()$job$
  );
exception when others then
  raise notice 'pg_cron の履歴自動削除設定をスキップしました（アプリを開いたときに画面側で削除されます）: %', sqlerrm;
end $$;

-- ============================================================
-- v2.2 追加分（2026-12-27）
-- カード・定例にURL（最大5件、http/httpsのみ画面側で検証）を追加。
-- urls は jsonb 配列（例 ["https://example.com/"]）。
-- 定例の自動生成でもURLをカードへ引き継ぎます。
-- 既存データには触れません（列追加のみ、初期値は空配列）。
-- 未実行の間もアプリは止まらず、URLは内容末尾の「【URL】」記法で
-- 保存・表示されます（実行後に編集・保存すると urls 列へ移ります）。
-- ============================================================
alter table public.handover_cards
  add column if not exists urls jsonb not null default '[]'::jsonb;
alter table public.handover_recurring
  add column if not exists urls jsonb not null default '[]'::jsonb;

-- 定例カードの自動生成：URLも引き継ぐ形に差し替え（ジョブ登録は既存のまま）
create or replace function public.handover_generate_recurring()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  today_jst date := (now() at time zone 'Asia/Tokyo')::date;
  rec record;
  new_id uuid;
begin
  for rec in
    select * from public.handover_recurring
    where active
      and (last_generated_on is null or last_generated_on <> today_jst)
      and (
        recurrence = 'daily'
        or (recurrence = 'weekly'  and weekday = extract(dow from today_jst)::integer)
        or (recurrence = 'monthly' and day_of_month = extract(day from today_jst)::integer)
      )
  loop
    if not exists (
      select 1 from public.handover_cards
      where recurring_id = rec.id and generated_on = today_jst
    ) then
      insert into public.handover_cards
        (category, destination, content, priority, author, assignee, deadline,
         status, photos, urls, recurring_id, generated_on)
      values
        (rec.category, '全員', rec.content, rec.priority, rec.author, rec.assignee,
         today_jst, 'new', '[]'::jsonb, coalesce(rec.urls, '[]'::jsonb), rec.id, today_jst)
      returning id into new_id;
      insert into public.handover_history (action, summary, card_id)
      values ('定例', '定例「' || rec.content || '」がボードに出ました', new_id);
    end if;
    update public.handover_recurring
       set last_generated_on = today_jst, updated_at = now(), version = version + 1
     where id = rec.id;
  end loop;
end;
$$;

-- ============================================================
-- v2.7 追加分（2026-12-27）
-- 区分（カード・定例のプルダウン選択肢）を全スタッフ共有で保存
-- （追加・名前変更・削除・並び替え）。
-- 既存カード・定例の category 文字列には触れません
-- （改名・削除しても既存表示はそのまま残ります）。
-- ============================================================
create table if not exists public.handover_categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 初期3件（テーブルが空のときだけ投入。全部削除した後は再投入されません）
insert into public.handover_categories (name, sort_order)
select v.name, v.sort_order
from (values
  ('予約', 1),
  ('設備', 2),
  ('清掃', 3)
) as v(name, sort_order)
where not exists (select 1 from public.handover_categories)
on conflict (name) do nothing;

alter table public.handover_categories enable row level security;

drop policy if exists "authenticated all" on public.handover_categories;
create policy "authenticated all" on public.handover_categories
  for all to authenticated using (true) with check (true);

grant select, insert, update, delete on public.handover_categories to authenticated;

-- リアルタイム反映：区分も publication に追加（既に追加済みなら飛ばす）
do $$
declare
  t text;
begin
  foreach t in array array['handover_categories'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
exception when others then
  raise notice 'realtime publication への区分追加をスキップしました: %', sqlerrm;
end $$;

-- ============================================================
-- v3.2 追加分（2026-12-27）：permission denied 対策
-- 全 handover_* テーブルの GRANT / RLS を冪等に張り直す。
-- セッション切れ（anon扱い）でも同じエラーになるため、アプリ側でも
-- 再ログイン案内を表示する（v3.2）。既存データには触れない。
-- ============================================================
do $$
declare
  t text;
begin
  foreach t in array array[
    'handover_cards','handover_destinations','handover_rule_categories',
    'handover_recurring','handover_history','handover_snapshots',
    'handover_templates','handover_staff','handover_categories'
  ] loop
    if to_regclass('public.' || t) is not null then
      execute format('alter table public.%I enable row level security', t);
      execute format('drop policy if exists "authenticated all" on public.%I', t);
      execute format(
        'create policy "authenticated all" on public.%I for all to authenticated using (true) with check (true)', t);
      execute format('grant select, insert, update, delete on public.%I to authenticated', t);
    end if;
  end loop;
end $$;

-- PostgREST のスキーマキャッシュを再読み込み
notify pgrst, 'reload schema';

-- v4.7 担当者確認チェック
alter table public.handover_cards add column if not exists confirmed_by text not null default '';
alter table public.handover_cards add column if not exists confirmed_at timestamptz;
notify pgrst, 'reload schema';

alter table public.handover_cards add column if not exists confirmations jsonb not null default '[]'::jsonb;
notify pgrst, 'reload schema';

-- v5.1 チーフ用パスコード（ハッシュのみ保存）
create table if not exists public.handover_chief (id integer primary key default 1, passcode_hash text not null default '', updated_at timestamptz not null default now());
insert into public.handover_chief (id) values (1) on conflict (id) do nothing;
alter table public.handover_chief enable row level security;
drop policy if exists "authenticated all" on public.handover_chief;
create policy "authenticated all" on public.handover_chief for all to authenticated using (true) with check (true);
grant select, insert, update, delete on public.handover_chief to authenticated;
notify pgrst, 'reload schema';
