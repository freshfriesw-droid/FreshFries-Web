-- Owner approved current staff reconciliation. Bind only corroborated identities, not names alone.
BEGIN;
DO $work$
DECLARE owner_id uuid; e record; staff_key uuid; profile_key uuid; n int; old ff_private.ff360_hr_identity_candidates%ROWTYPE; cnt int:=0;
BEGIN
 SELECT user_id INTO STRICT owner_id FROM public.ff_profiles WHERE role='manager' AND active;
 FOR e IN SELECT employee_code,master_data FROM ff_private.ff360_employee_master_refs WHERE source_present AND employee_code IN ('FF-EMP-0003','FF-EMP-0004','FF-EMP-0008','FF-EMP-0020','FF-EMP-0024','FF-EMP-0028','FF-EMP-0030','FF-EMP-0032') ORDER BY employee_code LOOP
  SELECT count(*),(array_agg(s.id))[1] INTO n,staff_key FROM public.ff_staff s JOIN public.ff_branches b ON b.id=s.branch_id
  WHERE s.active AND b.code=CASE e.master_data->>'branch' WHEN 'القاهرة' THEN 'cairo' WHEN 'سام مول' THEN 'sam_mall' WHEN 'الخمسين' THEN 'khamseen' END
  AND right(regexp_replace(coalesce(s.phone,''),'[^0-9]','','g'),9)=right(regexp_replace(coalesce(e.master_data->>'phone',''),'[^0-9]','','g'),9)
  AND length(regexp_replace(coalesce(e.master_data->>'phone',''),'[^0-9]','','g'))>=9
  AND (translate(btrim(s.name),'أإآ','ااا')=translate(btrim(e.master_data->>'name'),'أإآ','ااا') OR (e.employee_code='FF-EMP-0004' AND s.name='رضوان اليتيم'));
  IF n<>1 THEN RAISE EXCEPTION 'corroborated staff match unavailable';END IF;
  IF (SELECT count(*) FROM ff_private.ff360_employee_master_refs x WHERE x.source_present AND right(regexp_replace(coalesce(x.master_data->>'phone',''),'[^0-9]','','g'),9)=right(regexp_replace(coalesce(e.master_data->>'phone',''),'[^0-9]','','g'),9))<>1 THEN RAISE EXCEPTION 'shared source phone requires review';END IF;
  SELECT count(*),(array_agg(p.user_id))[1] INTO n,profile_key FROM public.ff_profiles p WHERE p.active AND translate(btrim(p.display_name),'أإآ','ااا')=translate(btrim(e.master_data->>'name'),'أإآ','ااا')
  AND EXISTS(SELECT 1 FROM public.ff_user_branches ub JOIN public.ff_staff s ON s.branch_id=ub.branch_id WHERE ub.user_id=p.user_id AND s.id=staff_key)
  AND p.role=(SELECT role FROM public.ff_staff WHERE id=staff_key);
  IF n>1 THEN RAISE EXCEPTION 'ambiguous account';END IF;
  IF e.employee_code='FF-EMP-0004' AND profile_key IS NULL THEN RAISE EXCEPTION 'abbreviated name lacks account corroboration';END IF;
  SELECT * INTO old FROM ff_private.ff360_hr_identity_candidates WHERE employee_code=e.employee_code FOR UPDATE;
  IF FOUND AND (old.staff_id IS NOT NULL AND old.staff_id IS DISTINCT FROM staff_key OR old.profile_user_id IS NOT NULL AND profile_key IS DISTINCT FROM old.profile_user_id) THEN RAISE EXCEPTION 'prior binding conflict';END IF;
  INSERT INTO ff_private.ff360_hr_identity_candidates(employee_code,profile_user_id,staff_id,match_method,state,verified_by,verification_ref)
  VALUES(e.employee_code,profile_key,staff_key,'explicit_evidence','verified',owner_id,'Owner directive 2026-12-04; unique source phone, matching identity and current branch, account role preserved')
  ON CONFLICT(employee_code) DO UPDATE SET profile_user_id=EXCLUDED.profile_user_id,staff_id=EXCLUDED.staff_id,match_method=EXCLUDED.match_method,state=EXCLUDED.state,verified_by=EXCLUDED.verified_by,verification_ref=EXCLUDED.verification_ref;
  -- Only fill/correct authoritative identity fields; do not touch assignment, role, shift, activity or history.
  UPDATE public.ff_staff SET name=e.master_data->>'name',phone=e.master_data->>'phone',updated_at=clock_timestamp() WHERE id=staff_key AND ROW(name,phone) IS DISTINCT FROM ROW(e.master_data->>'name',e.master_data->>'phone');
  cnt:=cnt+1;
 END LOOP;
 IF cnt<>8 THEN RAISE EXCEPTION 'expected eight corroborated identities';END IF;
END $work$;
COMMIT;