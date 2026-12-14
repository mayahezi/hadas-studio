-- Hadas Studio – database setup. Paste into Supabase > SQL Editor > Run (once).

create table if not exists public.projects (
  id text primary key,
  owner uuid not null default auth.uid() references auth.users on delete cascade,
  data jsonb not null,
  portal jsonb,
  share_token text unique,
  updated_at timestamptz not null default now()
);
alter table public.projects enable row level security;
drop policy if exists "own projects" on public.projects;
create policy "own projects" on public.projects for all
  using (owner = auth.uid()) with check (owner = auth.uid());

create table if not exists public.studio (
  owner uuid primary key default auth.uid() references auth.users on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.studio enable row level security;
drop policy if exists "own studio" on public.studio;
create policy "own studio" on public.studio for all
  using (owner = auth.uid()) with check (owner = auth.uid());

-- feedback written by clients through the portal link (only via the function below)
create table if not exists public.feedback (
  id bigserial primary key,
  project_id text not null references public.projects(id) on delete cascade,
  item_id text,
  kind text not null,          -- 'approve' | 'reject' | 'comment'
  comment text,
  created_at timestamptz not null default now()
);
alter table public.feedback enable row level security;
drop policy if exists "owner reads feedback" on public.feedback;
create policy "owner reads feedback" on public.feedback for select
  using (exists (select 1 from public.projects p where p.id = project_id and p.owner = auth.uid()));
drop policy if exists "owner deletes feedback" on public.feedback;
create policy "owner deletes feedback" on public.feedback for delete
  using (exists (select 1 from public.projects p where p.id = project_id and p.owner = auth.uid()));

-- client portal: read the shared subset by token
create or replace function public.get_portal(t text)
returns jsonb language sql security definer set search_path = public as $$
  select p.portal || jsonb_build_object('feedback',
           coalesce((select jsonb_agg(jsonb_build_object('item_id',f.item_id,'kind',f.kind,'comment',f.comment,'at',f.created_at) order by f.created_at)
                     from public.feedback f where f.project_id = p.id), '[]'::jsonb))
  from public.projects p
  where t is not null and length(t) >= 20 and p.share_token = t and p.portal is not null
$$;

-- client portal: approve / reject / comment
create or replace function public.portal_feedback(t text, item text, k text, c text)
returns boolean language plpgsql security definer set search_path = public as $$
declare pid text;
begin
  if k not in ('approve','reject','comment') then return false; end if;
  select id into pid from public.projects where t is not null and length(t) >= 20 and share_token = t and portal is not null;
  if pid is null then return false; end if;
  if (select count(*) from public.feedback where project_id = pid and created_at > now() - interval '1 hour') > 60 then return false; end if;
  insert into public.feedback(project_id, item_id, kind, comment) values (pid, left(item, 40), k, left(c, 1000));
  return true;
end $$;

revoke all on function public.get_portal(text) from public;
revoke all on function public.portal_feedback(text,text,text,text) from public;
grant execute on function public.get_portal(text) to anon, authenticated;
grant execute on function public.portal_feedback(text,text,text,text) to anon, authenticated;

-- storage: 'media' = photos/plans (public read, random file names); 'docs' = contracts (private)
insert into storage.buckets (id, name, public) values ('media','media', true) on conflict (id) do nothing;
insert into storage.buckets (id, name, public) values ('docs','docs', false) on conflict (id) do nothing;

drop policy if exists "media own write" on storage.objects;
create policy "media own write" on storage.objects for insert to authenticated
  with check (bucket_id in ('media','docs') and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "media own delete" on storage.objects;
create policy "media own delete" on storage.objects for delete to authenticated
  using (bucket_id in ('media','docs') and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "docs own read" on storage.objects;
create policy "docs own read" on storage.objects for select to authenticated
  using (bucket_id in ('media','docs') and (storage.foldername(name))[1] = auth.uid()::text);
