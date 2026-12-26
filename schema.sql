-- ============================================================
-- シフト引き継ぎボード 共有ウェブアプリ用スキーマ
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
-- 写真は最大3枚、圧縮済み JPEG の data URL を photos(jsonb 配列) に入れます（v1）。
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
