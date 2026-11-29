create or replace function public.save_senior_secondary_subjects(
  p_student_id uuid,
  p_class_id uuid,
  p_academic_session_id uuid,
  p_division text,
  p_offering_ids uuid[]
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  class_name text;
  previous_offering_ids uuid[];
  requested_offering_ids uuid[];
  changed_offering_ids uuid[];
  previous_division text;
  valid_count integer;
  core_count integer;
  stream_subject_count integer;
  optional_count integer;
begin
  if not public.can_manage_class_register(p_class_id, p_academic_session_id) then
    raise exception 'Not authorized to manage this class register' using errcode = '42501';
  end if;
  if p_division not in ('science', 'arts') then
    raise exception 'Choose Science or Arts for this student';
  end if;

  select regexp_replace(upper(trim(c.name)), '[[:space:]]+', ' ', 'g')
  into class_name
  from public.classes c
  where c.id = p_class_id and c.stage = 'secondary' and c.is_active;
  if class_name is null or class_name !~ '^SSS[[:space:]]*[23]([^0-9].*)?$' then
    raise exception 'Science and Arts divisions are only available in SSS 2 and SSS 3';
  end if;
  if not exists (
    select 1 from public.class_enrollments e
    where e.student_id = p_student_id
      and e.class_id = p_class_id
      and e.academic_session_id = p_academic_session_id
      and e.left_on is null
  ) then
    raise exception 'Student is not actively enrolled in this SSS class and session';
  end if;
  if coalesce(cardinality(p_offering_ids), 0) <> 9
     or (select count(distinct requested.offering_id)
         from unnest(p_offering_ids) as requested(offering_id)) <> 9 then
    raise exception 'Choose exactly 9 subjects for this student';
  end if;

  select count(*),
    count(*) filter (where o.senior_secondary_group = 'core'),
    count(*) filter (where o.senior_secondary_group = p_division),
    count(*) filter (where o.senior_secondary_group = 'optional')
  into valid_count, core_count, stream_subject_count, optional_count
  from unnest(p_offering_ids) requested(offering_id)
  join public.class_subject_offerings o
    on o.id = requested.offering_id
   and o.class_id = p_class_id
   and o.academic_session_id = p_academic_session_id
   and o.is_active
   and o.counts_toward_total
   and o.counts_toward_average
   and p_division = any(o.senior_secondary_eligible_streams);
  if valid_count <> 9 or core_count <> 5
     or stream_subject_count <> (case when p_division = 'arts' then 3 else 2 end)
     or optional_count <> (case when p_division = 'arts' then 1 else 2 end) then
    raise exception 'Select the 5 general subjects, all required stream subjects, and the correct number of optional subjects';
  end if;

  select coalesce(array_agg(selection.class_subject_offering_id order by selection.class_subject_offering_id),
    '{}'::uuid[])
  into previous_offering_ids
  from public.student_subject_selections selection
  where selection.student_id = p_student_id
    and selection.class_id = p_class_id
    and selection.academic_session_id = p_academic_session_id;
  select array_agg(requested.offering_id order by requested.offering_id)
  into requested_offering_ids
  from unnest(p_offering_ids) as requested(offering_id);
  select e.division into previous_division
  from public.class_enrollments e
  where e.student_id = p_student_id
    and e.class_id = p_class_id
    and e.academic_session_id = p_academic_session_id;

  select coalesce(array_agg(changed.offering_id), '{}'::uuid[])
  into changed_offering_ids
  from (
    select prior_choice.offering_id
    from unnest(previous_offering_ids) as prior_choice(offering_id)
    where not prior_choice.offering_id = any(requested_offering_ids)
    union
    select requested.offering_id
    from unnest(requested_offering_ids) as requested(offering_id)
    where not requested.offering_id = any(previous_offering_ids)
  ) changed;

  if previous_division is distinct from p_division
     and exists (
       select 1
       from public.student_subject_results r
       where r.student_id = p_student_id
         and r.class_id = p_class_id
         and r.academic_session_id = p_academic_session_id
         and (
           r.status <> 'draft'
           or exists (
             select 1
             from public.result_component_scores score
             where score.result_id = r.id
           )
         )
     ) then
    raise exception 'A student division cannot be changed after results have been saved';
  end if;

  if cardinality(changed_offering_ids) > 0
     and exists (
       select 1
       from public.student_subject_results r
       where r.student_id = p_student_id
         and r.class_id = p_class_id
         and r.academic_session_id = p_academic_session_id
         and r.class_subject_offering_id = any(changed_offering_ids)
         and (
           r.status <> 'draft'
           or exists (
             select 1
             from public.result_component_scores score
             where score.result_id = r.id
           )
         )
     ) then
    raise exception 'Subject choices with saved scores cannot be changed';
  end if;

  delete from public.student_subject_selections
  where student_id = p_student_id
    and class_id = p_class_id
    and academic_session_id = p_academic_session_id;
  insert into public.student_subject_selections (
    student_id, class_id, academic_session_id, class_subject_offering_id
  )
  select p_student_id, p_class_id, p_academic_session_id, requested.offering_id
  from unnest(p_offering_ids) as requested(offering_id);

  update public.class_enrollments
  set division = p_division
  where student_id = p_student_id
    and class_id = p_class_id
    and academic_session_id = p_academic_session_id;

  insert into public.audit_logs (actor_id, action, entity_type, entity_id, summary)
  values (
    auth.uid(),
    'update',
    'student_stream',
    p_student_id::text,
    jsonb_build_object(
      'class_id', p_class_id,
      'academic_session_id', p_academic_session_id,
      'division', p_division,
      'subject_count', 9
    )
  );
end;
$$;
