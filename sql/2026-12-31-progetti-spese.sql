-- Finanze: progetti di spesa (viaggi, compleanni…) con ripartizione tra più persone.
-- Da eseguire UNA volta nel SQL Editor del progetto Supabase "finanze" (si può rieseguire senza danni).
-- Aggiunge due tabelle nuove; non modifica né cancella quelle esistenti.
begin;

create table if not exists finanze.split_projects (
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  id         text not null,
  name       text not null default '',
  icon       text,
  members    jsonb not null default '[]' check (jsonb_typeof(members) = 'array'),
  closed     boolean not null default false,
  deleted    boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (user_id, id)
);

create table if not exists finanze.split_items (
  user_id       uuid not null default auth.uid() references auth.users (id) on delete cascade,
  id            text not null,
  project_owner uuid not null,
  project_id    text not null,
  kind          text not null default 'expense' check (kind in ('expense', 'pay')),
  payer         text not null,
  amount        numeric(12,2) not null check (amount >= 0),
  date          date not null,
  note          text,
  cat           text,
  mode          text not null default 'eq' check (mode in ('eq', 'qty', 'amt')),
  parts         jsonb not null default '{}' check (jsonb_typeof(parts) = 'object'),
  off           boolean not null default false,
  deleted       boolean not null default false,
  ok            boolean not null default false, -- deciso dal server: l'autore partecipava al progetto
  updated_at    timestamptz not null default now(),
  primary key (user_id, id)
);
create index if not exists split_items_project on finanze.split_items (project_owner, project_id);

-- L'altra persona di una condivisione attiva (id salvato all'accettazione o, in mancanza, email dell'invito)
create or replace function finanze.split_share_member(s finanze.shares) returns uuid
language sql stable security definer set search_path = '' as $$
  select coalesce((to_jsonb(s) ->> 'member_id')::uuid,
                  (select u.id from auth.users u where lower(u.email) = lower(s.member_email) limit 1))
$$;

-- Progetti che l'utente collegato può vedere: i suoi e quelli in cui è inserito tramite una condivisione attiva
create or replace function finanze.my_split_projects() returns table (project_owner uuid, project_id text)
language sql stable security definer set search_path = '' as $$
  select p.user_id, p.id from finanze.split_projects p where p.user_id = auth.uid()
  union
  select p.user_id, p.id
  from finanze.shares s
  join finanze.split_projects p
    on p.user_id = case when s.owner_id = auth.uid() then finanze.split_share_member(s) else s.owner_id end
   and p.members @> jsonb_build_array(jsonb_build_object('share_id', s.id::text))
  where s.status = 'active' and p.user_id <> auth.uid()
    and (s.owner_id = auth.uid() or finanze.split_share_member(s) = auth.uid())
$$;

create or replace function finanze.split_touch() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

-- Una riga di chi non partecipa viene accettata (così la coda offline non si blocca) ma nessun altro la vede
create or replace function finanze.split_items_check() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.updated_at := now();
  new.ok := new.user_id = new.project_owner
    or exists (select 1 from finanze.my_split_projects() m where m.project_owner = new.project_owner and m.project_id = new.project_id);
  if tg_op = 'UPDATE' and old.ok and old.project_owner = new.project_owner and old.project_id = new.project_id then new.ok := true; end if;
  return new;
end $$;

drop trigger if exists split_projects_touch on finanze.split_projects;
create trigger split_projects_touch before insert or update on finanze.split_projects for each row execute function finanze.split_touch();
drop trigger if exists split_items_check on finanze.split_items;
create trigger split_items_check before insert or update on finanze.split_items for each row execute function finanze.split_items_check();

alter table finanze.split_projects enable row level security;
alter table finanze.split_items enable row level security;

drop policy if exists split_projects_read on finanze.split_projects;
create policy split_projects_read on finanze.split_projects for select to authenticated
  using (user_id = (select auth.uid()) or (user_id, id) in (select m.project_owner, m.project_id from finanze.my_split_projects() m));
drop policy if exists split_projects_insert on finanze.split_projects;
create policy split_projects_insert on finanze.split_projects for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists split_projects_update on finanze.split_projects;
create policy split_projects_update on finanze.split_projects for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists split_items_read on finanze.split_items;
create policy split_items_read on finanze.split_items for select to authenticated
  using (user_id = (select auth.uid()) or (ok and (project_owner, project_id) in (select m.project_owner, m.project_id from finanze.my_split_projects() m)));
drop policy if exists split_items_insert on finanze.split_items;
create policy split_items_insert on finanze.split_items for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists split_items_update on finanze.split_items;
create policy split_items_update on finanze.split_items for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on finanze.split_projects, finanze.split_items from anon, public;
grant select, insert, update on finanze.split_projects, finanze.split_items to authenticated;
revoke all on function finanze.split_share_member(finanze.shares), finanze.my_split_projects(), finanze.split_items_check(), finanze.split_touch() from public, anon, authenticated;
grant execute on function finanze.my_split_projects() to authenticated;

commit;
notify pgrst, 'reload schema';
