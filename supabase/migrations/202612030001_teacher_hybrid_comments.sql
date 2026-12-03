create table public.student_class_teacher_comments (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null,
  class_id uuid not null,
  academic_session_id uuid not null,
  term_id uuid not null,
  comment text not null check (char_length(btrim(comment)) between 1 and 300),
  manually_edited boolean not null default false,
  teacher_id uuid not null references public.profiles (id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (student_id, class_id, academic_session_id, term_id),
  foreign key (student_id, class_id, academic_session_id)
    references public.class_enrollments (student_id, class_id, academic_session_id)
    on delete cascade,
  foreign key (term_id, academic_session_id)
    references public.terms (id, academic_session_id)
    on delete restrict
);

create unique index student_class_teacher_comments_unique_class_comment
  on public.student_class_teacher_comments (
    class_id,
    academic_session_id,
    term_id,
    lower(btrim(comment))
  );

alter table public.student_class_teacher_comments enable row level security;

create policy student_class_teacher_comments_read_assigned
  on public.student_class_teacher_comments
  for select to authenticated
  using (public.can_access_class_session(class_id, academic_session_id));

grant select on public.student_class_teacher_comments to authenticated;
revoke insert, update, delete on public.student_class_teacher_comments from authenticated;

create or replace function public.save_student_class_teacher_comment(
  p_student_id uuid,
  p_class_id uuid,
  p_academic_session_id uuid,
  p_term_id uuid,
  p_comment text,
  p_manually_edited boolean
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if not exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.is_active
  ) then
    raise exception 'An active account is required to save a class teacher comment'
      using errcode = '42501';
  end if;

  if not public.is_active_administrator()
     and not exists (
       select 1
       from public.class_teacher_assignments assignment
       join public.profiles p on p.id = assignment.teacher_id and p.is_active
       where assignment.teacher_id = auth.uid()
         and assignment.class_id = p_class_id
         and assignment.academic_session_id = p_academic_session_id
         and assignment.term_id = p_term_id
     ) then
    raise exception 'Only the assigned class teacher or an active administrator can save this comment'
      using errcode = '42501';
  end if;

  if p_comment is null or char_length(btrim(p_comment)) < 1
     or char_length(btrim(p_comment)) > 300 then
    raise exception 'Class teacher comments must contain between 1 and 300 characters';
  end if;

  if not exists (
    select 1
    from public.class_enrollments enrollment
    where enrollment.student_id = p_student_id
      and enrollment.class_id = p_class_id
      and enrollment.academic_session_id = p_academic_session_id
  ) then
    raise exception 'Student is not enrolled in this class and academic session';
  end if;

  insert into public.student_class_teacher_comments (
    student_id,
    class_id,
    academic_session_id,
    term_id,
    comment,
    manually_edited,
    teacher_id
  )
  values (
    p_student_id,
    p_class_id,
    p_academic_session_id,
    p_term_id,
    btrim(p_comment),
    coalesce(p_manually_edited, false),
    auth.uid()
  )
  on conflict (student_id, class_id, academic_session_id, term_id) do update
  set comment = excluded.comment,
      manually_edited = excluded.manually_edited,
      teacher_id = auth.uid(),
      updated_at = now();
exception
  when unique_violation then
    raise exception 'That comment is already used for another student in this class and term. Generate or write a different comment.'
      using errcode = '23505';
end;
$$;

revoke all on function public.save_student_class_teacher_comment(uuid, uuid, uuid, uuid, text, boolean)
  from public, anon;
grant execute on function public.save_student_class_teacher_comment(uuid, uuid, uuid, uuid, text, boolean)
  to authenticated;

notify pgrst, 'reload schema';
