-- Studexa branch setup for the EXISTING OneLearn / OneHome Supabase project.
-- Keeps school IDs, memberships, homework, reading records and progress unchanged.
BEGIN;
CREATE TABLE IF NOT EXISTS public.sx_requests (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), school text NOT NULL, contact text NOT NULL,
 email text NOT NULL, role text NOT NULL, products text[] NOT NULL,
 message text NOT NULL DEFAULT '', status text NOT NULL DEFAULT 'new',
 school_id uuid REFERENCES public.ol_schools(id), created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.sx_schools (
 school_id uuid PRIMARY KEY REFERENCES public.ol_schools(id),
 products text[] NOT NULL DEFAULT ARRAY['maths','reading'], joined_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.sx_news (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), title text NOT NULL, body text NOT NULL,
 published boolean NOT NULL DEFAULT false, updated_at timestamptz NOT NULL DEFAULT now()
);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['sx_requests','sx_schools','sx_news'] LOOP
 EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC,anon,authenticated',t);
 END LOOP; END $$;
CREATE INDEX IF NOT EXISTS sx_requests_email ON public.sx_requests(email,created_at);
CREATE OR REPLACE FUNCTION public.sx_api(p_action text,p_data jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE result jsonb; products text[]; mail text; req public.sx_requests; sid uuid; school public.ol_schools; nid uuid;
BEGIN
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' OR octet_length(p_data::text)>20000 THEN RAISE EXCEPTION 'Invalid request.'; END IF;
 IF p_action='news' THEN
  RETURN coalesce((SELECT jsonb_agg(v) FROM (SELECT id,title,body,updated_at FROM public.sx_news WHERE published ORDER BY updated_at DESC LIMIT 6) v),'[]');
 END IF;
 IF p_action='request' THEN
  mail:=lower(trim(p_data->>'email'));products:=ARRAY(SELECT DISTINCT v FROM jsonb_array_elements_text(p_data->'products') v);
  IF mail IS NULL OR mail !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' OR length(mail)>254
   OR coalesce(length(trim(p_data->>'school')),0) NOT BETWEEN 2 AND 160
   OR coalesce(length(trim(p_data->>'contact')),0) NOT BETWEEN 2 AND 100
   OR coalesce(length(trim(p_data->>'role')),0) NOT BETWEEN 2 AND 100
   OR length(coalesce(p_data->>'message',''))>3000
   OR cardinality(products) NOT BETWEEN 1 AND 3 OR NOT products<@ARRAY['maths','reading','edexia']
   OR p_data->>'staff' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Check your school, contact details and chosen services.'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(mail,72));
  IF EXISTS(SELECT 1 FROM public.sx_requests WHERE email=mail AND created_at>now()-interval '1 day') THEN RAISE EXCEPTION 'We already have a request from this email today.'; END IF;
  INSERT INTO public.sx_requests(school,contact,email,role,products,message) VALUES(trim(p_data->>'school'),trim(p_data->>'contact'),mail,trim(p_data->>'role'),products,coalesce(p_data->>'message',''));
  RETURN '{"received":true}';
 END IF;
 IF p_action='school' THEN
  SELECT * INTO school FROM public.ol_schools WHERE slug=p_data->>'slug' AND active;
  IF school.id IS NULL THEN RAISE EXCEPTION 'School not found. Check the school address supplied by your teacher.'; END IF;
  RETURN jsonb_build_object('name',school.name,'slug',school.slug,'products',coalesce((SELECT x.products FROM public.sx_schools x WHERE x.school_id=school.id),ARRAY['maths','reading']));
 END IF;
 IF p_action='me' THEN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in first.'; END IF;
  result:=public.ol_me();
  RETURN result||jsonb_build_object('services',coalesce((SELECT jsonb_object_agg(s.school_id::text,s.products) FROM public.sx_schools s JOIN public.ol_members m ON m.school_id=s.school_id WHERE m.user_id=auth.uid()),'{}'));
 END IF;
 IF NOT public.ol_owner() THEN RAISE EXCEPTION 'Studexa Control Room is for the platform owner only.'; END IF;
 IF p_action='dashboard' THEN
  RETURN jsonb_build_object('requests',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY created_at DESC) FROM public.sx_requests r),'[]'),
   'schools',coalesce((SELECT jsonb_agg(jsonb_build_object('id',s.id,'slug',s.slug,'name',s.name,'active',s.active,'connected',x.school_id IS NOT NULL,'products',coalesce(x.products,ARRAY['maths','reading'])) ORDER BY s.name) FROM public.ol_schools s LEFT JOIN public.sx_schools x ON x.school_id=s.id),'[]'),
   'news',coalesce((SELECT jsonb_agg(to_jsonb(n) ORDER BY updated_at DESC) FROM public.sx_news n),'[]'));
 END IF;
 IF p_action IN ('connect','approve','create') THEN
  products:=ARRAY(SELECT DISTINCT v FROM jsonb_array_elements_text(p_data->'products') v);
  IF cardinality(products) NOT BETWEEN 1 AND 3 OR NOT products<@ARRAY['maths','reading','edexia'] THEN RAISE EXCEPTION 'Choose Maths, Reading and/or Edexia.'; END IF;
  IF p_action IN ('approve','create') THEN
   SELECT * INTO req FROM public.sx_requests WHERE id=(p_data->>'request')::uuid FOR UPDATE;
   IF req.id IS NULL OR req.status<>'new' THEN RAISE EXCEPTION 'This request is no longer awaiting review.'; END IF;
  END IF;
  IF p_action='create' THEN
   result:=public.ol_provision(p_data->>'slug',req.school,req.email);sid:=(result->>'id')::uuid;
  ELSE
   sid:=(p_data->>'school')::uuid;
   SELECT * INTO school FROM public.ol_schools WHERE id=sid AND active;
   IF school.id IS NULL THEN RAISE EXCEPTION 'Choose an active school.'; END IF;
   result:=jsonb_build_object('id',sid,'slug',school.slug);
   -- Linking a school does not grant the requester staff privileges automatically.
  END IF;
  INSERT INTO public.sx_schools(school_id,products) VALUES(sid,products) ON CONFLICT(school_id) DO UPDATE SET products=excluded.products;
  IF req.id IS NOT NULL THEN UPDATE public.sx_requests SET status='approved',school_id=sid WHERE id=req.id; END IF;
  INSERT INTO public.ol_events(actor,school_id,action) VALUES(auth.uid(),sid,'Studexa school connected / services updated');
  RETURN result;
 END IF;
 IF p_action='decline' THEN
  UPDATE public.sx_requests SET status='declined' WHERE id=(p_data->>'id')::uuid AND status='new';
  IF NOT FOUND THEN RAISE EXCEPTION 'This request is no longer awaiting review.'; END IF;
  RETURN '{"saved":true}';
 END IF;
 IF p_action='invite' THEN
  sid:=(p_data->>'school')::uuid;
  IF NOT EXISTS(SELECT 1 FROM public.sx_schools x JOIN public.ol_schools s ON s.id=x.school_id WHERE x.school_id=sid AND s.active) THEN RAISE EXCEPTION 'Connect an active school to Studexa first.'; END IF;
  RETURN jsonb_build_object('code',public.ol_issue(sid,p_data->>'email','admin'));
 END IF;
 IF p_action='news_save' THEN
  IF coalesce(length(trim(p_data->>'title')),0) NOT BETWEEN 2 AND 140 OR coalesce(length(trim(p_data->>'body')),0) NOT BETWEEN 10 AND 5000 THEN RAISE EXCEPTION 'Use a title of 2–140 characters and an update of 10–5000 characters.'; END IF;
  nid:=coalesce(nullif(p_data->>'id','')::uuid,gen_random_uuid());
  INSERT INTO public.sx_news(id,title,body,published) VALUES(nid,trim(p_data->>'title'),trim(p_data->>'body'),coalesce((p_data->>'published')::boolean,false))
  ON CONFLICT(id) DO UPDATE SET title=excluded.title,body=excluded.body,published=excluded.published,updated_at=now();
  RETURN jsonb_build_object('id',nid);
 END IF;
 RAISE EXCEPTION 'Unknown Studexa action.';
END $$;
REVOKE ALL ON FUNCTION public.sx_api(text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sx_api(text,jsonb) TO anon,authenticated;
COMMIT;
