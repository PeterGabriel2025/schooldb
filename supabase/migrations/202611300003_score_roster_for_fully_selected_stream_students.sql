create or replace function public.get_senior_secondary_score_roster(
  p_class_id uuid,
  p_academic_session_id uuid,
  p_term_id uuid,
  p_class_subject_offering_id uuid
)
returns table (student_id uuid)
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select enrollment.student_id
  from public.class_enrollments enrollment
  join public.classes class_record on class_record.id = enrollment.class_id
  join public.profiles profile on profile.id = auth.uid() and profile.is_active
  join public.terms term_record
    on term_record.id = p_term_id
   and term_record.academic_session_id = enrollment.academic_session_id
  join public.class_subject_offerings offering
    on offering.id = p_class_subject_offering_id
   and offering.class_id = enrollment.class_id
   and offering.academic_session_id = enrollment.academic_session_id
   and offering.is_active
  where enrollment.class_id = p_class_id
    and enrollment.academic_session_id = p_academic_session_id
    and enrollment.left_on is null
    and enrollment.division in ('arts', 'science')
    and class_record.stage = 'secondary'
    and regexp_replace(upper(trim(class_record.name)), '[[:space:]]+', ' ', 'g')
      ~ '^SSS[[:space:]]*[23]([^0-9].*)?$'
    and (
      select count(*)
      from public.student_subject_selections selection
      join public.class_subject_offerings selected_offering
        on selected_offering.id = selection.class_subject_offering_id
       and selected_offering.class_id = enrollment.class_id
       and selected_offering.academic_session_id = enrollment.academic_session_id
       and selected_offering.is_active
       and selected_offering.counts_toward_total
       and selected_offering.counts_toward_average
       and enrollment.division = any(selected_offering.senior_secondary_eligible_streams)
      where selection.student_id = enrollment.student_id
        and selection.class_id = enrollment.class_id
        and selection.academic_session_id = enrollment.academic_session_id
    ) = 9
    and exists (
      select 1
      from public.student_subject_selections selected_subject
      where selected_subject.student_id = enrollment.student_id
        and selected_subject.class_id = enrollment.class_id
        and selected_subject.academic_session_id = enrollment.academic_session_id
        and selected_subject.class_subject_offering_id = offering.id
        and enrollment.division = any(offering.senior_secondary_eligible_streams)
    )
    and (
      public.is_active_administrator()
      or (
        not public.is_scoped_permission_denied(
          'results.edit',
          enrollment.class_id,
          offering.subject_id,
          enrollment.academic_session_id
        )
        and (
          public.has_scoped_permission(
            'results.edit',
            enrollment.class_id,
            offering.subject_id,
            enrollment.academic_session_id
          )
          or exists (
            select 1
            from public.subject_teacher_assignments assignment
            where assignment.teacher_id = auth.uid()
              and assignment.class_subject_offering_id = offering.id
              and assignment.term_id = term_record.id
          )
        )
      )
    );
$$;

revoke all on function public.get_senior_secondary_score_roster(uuid, uuid, uuid, uuid)
  from public, anon;
grant execute on function public.get_senior_secondary_score_roster(uuid, uuid, uuid, uuid)
  to authenticated;

notify pgrst, 'reload schema';
