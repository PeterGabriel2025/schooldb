create table public.principal_comment_library (
  id uuid primary key default gen_random_uuid(),
  category text not null check (category in (
    'outstanding', 'excellent', 'good', 'fair', 'needs_improvement'
  )),
  comment text not null check (char_length(btrim(comment)) between 1 and 300),
  display_order smallint not null default 0,
  is_active boolean not null default true,
  created_by uuid references public.profiles (id) on delete set null,
  updated_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.principal_comment_library enable row level security;

create table public.student_principal_comments (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.students (id) on delete cascade,
  class_id uuid not null references public.classes (id) on delete cascade,
  academic_session_id uuid not null references public.academic_sessions (id) on delete cascade,
  term_id uuid not null references public.terms (id) on delete cascade,
  library_comment_id uuid references public.principal_comment_library (id) on delete set null,
  comment text not null check (char_length(btrim(comment)) between 1 and 300),
  manually_edited boolean not null default false,
  approved_by uuid not null references public.profiles (id) on delete restrict,
  approved_at timestamptz not null default now(),
  updated_by uuid not null references public.profiles (id) on delete restrict,
  updated_at timestamptz not null default now(),
  unique (student_id, class_id, academic_session_id, term_id)
);

alter table public.student_principal_comments enable row level security;

create policy principal_comment_library_read
  on public.principal_comment_library
  for select to authenticated
  using (true);

create policy student_principal_comments_read_assigned
  on public.student_principal_comments
  for select to authenticated
  using (public.can_access_class_session(class_id, academic_session_id));

grant select on public.principal_comment_library to authenticated;
grant select on public.student_principal_comments to authenticated;
revoke insert, update, delete on public.principal_comment_library from authenticated;
revoke insert, update, delete on public.student_principal_comments from authenticated;

insert into public.principal_comment_library
  (category, comment, display_order, created_by)
values
  ('outstanding', 'An exceptional performance. Keep up the excellent work and continue to aim higher.', 1, null),
  ('outstanding', 'A highly impressive result. Your dedication and consistency are commendable.', 2, null),
  ('outstanding', 'Excellent achievement. You have demonstrated outstanding knowledge and commitment.', 3, null),
  ('excellent', 'A very good result. Continue to work hard and improve steadily across all subjects.', 1, null),
  ('excellent', 'You performed creditably this term. Greater effort can lead to an even better result.', 2, null),
  ('excellent', 'A commendable performance. Maintain this standard and remain focused on your studies.', 3, null),
  ('good', 'A good performance. With more concentration and practice, you can achieve greater success.', 1, null),
  ('good', 'You made satisfactory progress this term. Apply yourself more consistently in the next term.', 2, null),
  ('good', 'A fair result with clear potential for improvement. Continue to study with determination.', 3, null),
  ('fair', 'You have shown some progress, but greater effort is required to improve your performance.', 1, null),
  ('fair', 'A fair attempt this term. Focus more on weak subjects and participate actively in class.', 2, null),
  ('fair', 'There is room for improvement. With regular study and good discipline, better results are achievable.', 3, null),
  ('needs_improvement', 'Your performance needs improvement. Please work harder and seek help in difficult subjects.', 1, null),
  ('needs_improvement', 'More serious effort is required next term. Improved concentration and consistency are essential.', 2, null),
  ('needs_improvement', 'A below-average performance. With dedication, discipline, and support, improvement is possible.', 3, null);

create or replace function public.add_principal_comment_library(p_category text, p_comment text)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  next_id uuid;
  next_order smallint;
begin
  if not public.is_active_administrator() then
    raise exception 'Only an active administrator can manage principal comments'
      using errcode = '42501';
  end if;
  if p_category not in ('outstanding', 'excellent', 'good', 'fair', 'needs_improvement') then
    raise exception 'Choose a valid comment performance category';
  end if;
  if p_comment is null or char_length(btrim(p_comment)) < 1 or char_length(btrim(p_comment)) > 300 then
    raise exception 'Principal comments must contain between 1 and 300 characters';
  end if;
  select coalesce(max(display_order), 0) + 1
  into next_order
  from public.principal_comment_library
  where category = p_category and is_active;
  insert into public.principal_comment_library (
    category, comment, display_order, is_active, created_by, updated_by
  )
  values (p_category, btrim(p_comment), next_order, true, auth.uid(), auth.uid())
  returning id into next_id;
  return next_id;
end;
$$;

create or replace function public.update_principal_comment_library(
  p_comment_id uuid,
  p_category text,
  p_comment text
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if not public.is_active_administrator() then
    raise exception 'Only an active administrator can manage principal comments'
      using errcode = '42501';
  end if;
  if p_category not in ('outstanding', 'excellent', 'good', 'fair', 'needs_improvement') then
    raise exception 'Choose a valid comment performance category';
  end if;
  if p_comment is null or char_length(btrim(p_comment)) < 1 or char_length(btrim(p_comment)) > 300 then
    raise exception 'Principal comments must contain between 1 and 300 characters';
  end if;
  update public.principal_comment_library
  set category = p_category,
      comment = btrim(p_comment),
      updated_by = auth.uid(),
      updated_at = now()
  where id = p_comment_id and is_active;
  if not found then
    raise exception 'Comment library entry not found';
  end if;
end;
$$;

create or replace function public.delete_principal_comment_library(p_comment_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if not public.is_active_administrator() then
    raise exception 'Only an active administrator can manage principal comments'
      using errcode = '42501';
  end if;
  update public.principal_comment_library
  set is_active = false,
      updated_by = auth.uid(),
      updated_at = now()
  where id = p_comment_id and is_active;
  if not found then
    raise exception 'Comment library entry not found';
  end if;
end;
$$;

create or replace function public.save_student_principal_comment(
  p_student_id uuid,
  p_class_id uuid,
  p_academic_session_id uuid,
  p_term_id uuid,
  p_library_comment_id uuid,
  p_comment text,
  p_manually_edited boolean
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if not public.can_manage_class_register(p_class_id, p_academic_session_id) then
    raise exception 'Not authorized to approve principal comments'
      using errcode = '42501';
  end if;
  if p_comment is null or char_length(btrim(p_comment)) < 1 or char_length(btrim(p_comment)) > 300 then
    raise exception 'Principal comments must contain between 1 and 300 characters';
  end if;
  if not exists (
    select 1
    from public.class_enrollments e
    where e.student_id = p_student_id
      and e.class_id = p_class_id
      and e.academic_session_id = p_academic_session_id
      and e.left_on is null
  ) then
    raise exception 'Student is not actively enrolled in this class and session';
  end if;
  if p_library_comment_id is not null and not exists (
    select 1
    from public.principal_comment_library
    where id = p_library_comment_id and is_active
  ) then
    raise exception 'Selected library comment is not active';
  end if;
  insert into public.student_principal_comments (
    student_id, class_id, academic_session_id, term_id,
    library_comment_id, comment, manually_edited,
    approved_by, approved_at, updated_by, updated_at
  )
  values (
    p_student_id, p_class_id, p_academic_session_id, p_term_id,
    p_library_comment_id, btrim(p_comment), coalesce(p_manually_edited, false),
    auth.uid(), now(), auth.uid(), now()
  )
  on conflict (student_id, class_id, academic_session_id, term_id) do update
  set library_comment_id = excluded.library_comment_id,
      comment = excluded.comment,
      manually_edited = excluded.manually_edited,
      updated_by = auth.uid(),
      updated_at = now();
end;
$$;

revoke all on function public.add_principal_comment_library(text, text) from public;
revoke all on function public.update_principal_comment_library(uuid, text, text) from public;
revoke all on function public.delete_principal_comment_library(uuid) from public;
revoke all on function public.save_student_principal_comment(uuid, uuid, uuid, uuid, uuid, text, boolean) from public;
grant execute on function public.add_principal_comment_library(text, text) to authenticated;
grant execute on function public.update_principal_comment_library(uuid, text, text) to authenticated;
grant execute on function public.delete_principal_comment_library(uuid) to authenticated;
grant execute on function public.save_student_principal_comment(uuid, uuid, uuid, uuid, uuid, text, boolean) to authenticated;
