-- Tindahan shared list. Run once in Supabase: SQL Editor > New query > paste > Run.
-- Phones save first and sync later, so:
--   * nothing is ever erased; removed rows are marked deleted
--   * the newest change wins (changed_at), and synced_at tells phones what is new
-- Money is in centavos.

create table public.items (
  user_id uuid not null default auth.uid() references auth.users (id) on delete restrict,
  id text not null,
  name text not null,
  price integer not null check (price > 0),
  unit text not null default 'piece',
  cat text not null default '',
  aka text not null default '',
  deleted boolean not null default false,
  changed_at bigint not null,
  synced_at timestamptz not null default now(),
  primary key (user_id, id)
);

create table public.people (
  user_id uuid not null default auth.uid() references auth.users (id) on delete restrict,
  id text not null,
  name text not null,
  tel text not null default '',
  deleted boolean not null default false,
  changed_at bigint not null,
  synced_at timestamptz not null default now(),
  primary key (user_id, id)
);

-- One row per utang (positive) or payment (negative). The balance is always the sum.
-- No foreign key to people on purpose: a phone may send an entry for someone the other phone just removed,
-- and the utang must be kept.
create table public.utang_entries (
  user_id uuid not null default auth.uid() references auth.users (id) on delete restrict,
  id text not null,
  person_id text not null,
  at bigint not null,
  amount integer not null,
  note text not null default '',
  items jsonb,
  deleted boolean not null default false,
  changed_at bigint not null,
  synced_at timestamptz not null default now(),
  primary key (user_id, id)
);

create table public.sales (
  user_id uuid not null default auth.uid() references auth.users (id) on delete restrict,
  id text not null,
  at bigint not null,
  total integer not null,
  owed integer not null default 0,
  who text,
  items jsonb not null default '[]'::jsonb,
  deleted boolean not null default false,
  changed_at bigint not null,
  synced_at timestamptz not null default now(),
  primary key (user_id, id)
);

create index items_sync on public.items (user_id, synced_at);
create index people_sync on public.people (user_id, synced_at);
create index utang_entries_sync on public.utang_entries (user_id, synced_at);
create index sales_sync on public.sales (user_id, synced_at);

create function public.sync_stamp() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  -- a phone with a wrong clock can't claim to be from the future
  new.changed_at := least(new.changed_at, (extract(epoch from clock_timestamp()) * 1000)::bigint);
  if tg_op = 'UPDATE' and new.changed_at < old.changed_at then
    return null; -- an older change arriving late is ignored
  end if;
  new.synced_at := clock_timestamp();
  return new;
end $$;
revoke execute on function public.sync_stamp() from public, anon, authenticated;

create trigger items_stamp before insert or update on public.items for each row execute function public.sync_stamp();
create trigger people_stamp before insert or update on public.people for each row execute function public.sync_stamp();
create trigger utang_entries_stamp before insert or update on public.utang_entries for each row execute function public.sync_stamp();
create trigger sales_stamp before insert or update on public.sales for each row execute function public.sync_stamp();

-- Only the signed-in family account can see or change its own rows. No one can erase rows.
do $$
declare t text;
begin
  foreach t in array array['items', 'people', 'utang_entries', 'sales'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select, insert, update on public.%I to authenticated', t);
    execute format('create policy "family reads" on public.%I for select to authenticated using ((select auth.uid()) = user_id)', t);
    execute format('create policy "family adds" on public.%I for insert to authenticated with check ((select auth.uid()) = user_id)', t);
    execute format('create policy "family changes" on public.%I for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id)', t);
  end loop;
end $$;
