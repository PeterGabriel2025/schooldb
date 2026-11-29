do $$
declare
  session_record record;
  section_components jsonb;
  subject_spec record;
  class_record record;
  selected_subject_id uuid;
  offering_id uuid;
  scheme_id uuid;
  component jsonb;
  class_pattern text;
begin
  select settings.components
  into section_components
  from public.section_assessment_settings settings
  where settings.stage = 'secondary';

  if section_components is null then
    raise exception 'Cannot add senior-secondary subjects: configure the Secondary assessment scheme first';
  end if;

  for session_record in
    select s.id
    from public.academic_sessions s
    where s.is_active
    order by s.is_current desc, s.starts_on desc
  loop
    for subject_spec in
      select *
      from (values
        ('Mathematics', array['MATHEMATICS', 'MATHS']::text[], 'sss23'),
        ('English Studies', array['ENGLISH STUDIES', 'ENGLISH', 'ENGLISH LANGUAGE']::text[], 'sss23'),
        ('Economics', array['ECONOMICS']::text[], 'sss23'),
        ('Civic Education', array['CIVIC EDUCATION', 'CIVIC']::text[], 'sss23'),
        ('Biology', array['BIOLOGY']::text[], 'sss23'),
        ('Government', array['GOVERNMENT', 'GOVT']::text[], 'sss23'),
        ('Literature', array['LITERATURE', 'LITERATURE IN ENGLISH', 'LITERATURE-IN-ENGLISH']::text[], 'sss23'),
        ('CRS', array['CRS', 'CHRISTIAN RELIGIOUS STUDIES']::text[], 'sss23'),
        ('Chemistry', array['CHEMISTRY']::text[], 'sss23'),
        ('Physics', array['PHYSICS']::text[], 'sss23'),
        ('Data Processing', array['DATA PROCESSING']::text[], 'sss23'),
        ('Marketing', array['MARKETING']::text[], 'sss23'),
        ('Agriculture', array['AGRICULTURE', 'AGRICULTURAL SCIENCE', 'AGRIC SCIENCE']::text[], 'sss23'),
        ('Asusu Igbo', array['ASUSU IGBO', 'IGBO', 'IGBO LANGUAGE']::text[], 'sss23'),
        ('Physics', array['PHYSICS']::text[], 'sss1'),
        ('Commerce', array['COMMERCE']::text[], 'sss1'),
        ('Agriculture', array['AGRICULTURE', 'AGRICULTURAL SCIENCE', 'AGRIC SCIENCE']::text[], 'sss1')
      ) as requested(subject_name, aliases, class_level)
    loop
      class_pattern := case subject_spec.class_level
        when 'sss1' then '^SSS[[:space:]]*1([^0-9].*)?$'
        else '^SSS[[:space:]]*[23]([^0-9].*)?$'
      end;

      for class_record in
        select c.id
        from public.classes c
        where c.is_active
          and c.stage = 'secondary'
          and regexp_replace(upper(trim(c.name)), '[[:space:]]+', ' ', 'g') ~ class_pattern
        order by c.name
      loop
        selected_subject_id := null;
        select s.id
        into selected_subject_id
        from public.class_subject_offerings o
        join public.subjects s on s.id = o.subject_id
        where o.class_id = class_record.id
          and o.academic_session_id = session_record.id
          and regexp_replace(upper(trim(s.name)), '[[:space:]]+', ' ', 'g')
            = any(subject_spec.aliases)
        order by o.is_active desc, o.created_at, s.id
        limit 1;

        if selected_subject_id is null then
          select s.id
          into selected_subject_id
          from public.subjects s
          where regexp_replace(upper(trim(s.name)), '[[:space:]]+', ' ', 'g')
            = any(subject_spec.aliases)
          order by array_position(
            subject_spec.aliases,
            regexp_replace(upper(trim(s.name)), '[[:space:]]+', ' ', 'g')
          ), s.id
          limit 1;
        end if;

        if selected_subject_id is null then
          insert into public.subjects (name)
          values (subject_spec.subject_name)
          returning id into selected_subject_id;
        else
          update public.subjects
          set is_active = true
          where id = selected_subject_id;
        end if;

        insert into public.class_subject_offerings (
          class_id, subject_id, academic_session_id, is_active
        )
        values (
          class_record.id, selected_subject_id, session_record.id, true
        )
        on conflict (class_id, subject_id, academic_session_id) do update
          set is_active = true
        returning id into offering_id;

        if not exists (
          select 1
          from public.assessment_schemes s
          where s.class_subject_offering_id = offering_id
            and s.is_current
        ) then
          insert into public.assessment_schemes (
            class_subject_offering_id, name, is_current
          )
          values (offering_id, 'Secondary section assessment', true)
          returning id into scheme_id;

          for component in
            select value from jsonb_array_elements(section_components)
          loop
            insert into public.assessment_components (
              assessment_scheme_id, code, name, max_score, display_order,
              counts_toward_total, is_required
            )
            values (
              scheme_id,
              component->>'code',
              component->>'name',
              (component->>'max_score')::numeric,
              (component->>'display_order')::smallint,
              (component->>'counts_toward_total')::boolean,
              coalesce((component->>'is_required')::boolean, true)
            );
          end loop;
        end if;
      end loop;
    end loop;
  end loop;
end;
$$;
