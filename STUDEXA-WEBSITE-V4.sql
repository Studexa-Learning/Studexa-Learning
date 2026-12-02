-- Adds Edexia to request and service validation. No existing school records are changed.
BEGIN;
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

-- Studexa website: recorded video demonstration requests.
-- Run once in the existing Studexa Supabase SQL Editor. Safe to rerun.
-- Requires the existing STUDEXA-SETUP.sql and OneLearn platform setup.
-- Does not delete or migrate school accounts, homework or progress.
BEGIN;
CREATE TABLE IF NOT EXISTS public.sx_video_requests (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 school text NOT NULL, contact text NOT NULL, email text NOT NULL,
 role text NOT NULL, products text[] NOT NULL, message text NOT NULL DEFAULT '',
 status text NOT NULL DEFAULT 'new' CHECK(status IN ('new','in_progress','sent','closed')),
 created_at timestamptz NOT NULL DEFAULT now(),updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sx_video_requests_email_date ON public.sx_video_requests(email,created_at DESC);
ALTER TABLE public.sx_video_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.sx_video_requests FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.sx_video_demo(p_action text,p_data jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE mail text; products text[]; result jsonb;
BEGIN
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' OR octet_length(p_data::text)>20000 THEN RAISE EXCEPTION 'Invalid request.'; END IF;
 IF p_action='request' THEN
  IF jsonb_typeof(p_data->'products') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Choose at least one product.'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_data->'products') v WHERE jsonb_typeof(v) IS DISTINCT FROM 'string') THEN RAISE EXCEPTION 'Invalid product.'; END IF;
  mail:=lower(trim(p_data->>'email'));
  products:=ARRAY(SELECT DISTINCT v FROM jsonb_array_elements_text(p_data->'products') v);
  IF mail IS NULL OR mail !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' OR length(mail)>254
   OR coalesce(length(trim(p_data->>'school')),0) NOT BETWEEN 2 AND 160
   OR coalesce(length(trim(p_data->>'contact')),0) NOT BETWEEN 2 AND 100
   OR coalesce(length(trim(p_data->>'role')),0) NOT BETWEEN 2 AND 100
   OR length(coalesce(p_data->>'message',''))>3000
   OR cardinality(products) NOT BETWEEN 1 AND 3 OR NOT products<@ARRAY['maths','reading','edexia']
   OR p_data->>'staff' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Check your school, contact details and chosen products.'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(mail,73));
  IF EXISTS(SELECT 1 FROM public.sx_video_requests WHERE email=mail AND created_at>now()-interval '1 day') THEN RAISE EXCEPTION 'We already have a video request from this email today.'; END IF;
  INSERT INTO public.sx_video_requests(school,contact,email,role,products,message)
   VALUES(trim(p_data->>'school'),trim(p_data->>'contact'),mail,trim(p_data->>'role'),products,coalesce(p_data->>'message',''));
  RETURN '{"received":true}';
 END IF;
 IF public.ol_owner() IS DISTINCT FROM true THEN RAISE EXCEPTION 'Platform owner only.'; END IF;
 IF p_action='list' THEN
  RETURN coalesce((SELECT jsonb_agg(t ORDER BY t.created_at DESC) FROM (SELECT * FROM public.sx_video_requests ORDER BY created_at DESC LIMIT 1000) t),'[]');
 ELSIF p_action='update' THEN
  IF coalesce(p_data->>'status','') NOT IN ('new','in_progress','sent','closed') THEN RAISE EXCEPTION 'Choose a valid status.'; END IF;
  UPDATE public.sx_video_requests SET status=p_data->>'status',updated_at=now() WHERE id=(p_data->>'id')::uuid;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.'; END IF;
  RETURN '{"saved":true}';
 END IF;
 RAISE EXCEPTION 'Unknown action.';
END $$;
REVOKE ALL ON FUNCTION public.sx_video_demo(text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sx_video_demo(text,jsonb) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;

-- Adds an owner-controlled Studexa website announcement. Safe to rerun.
-- Existing Studexa / OneLearn setup must already be installed.
BEGIN;
CREATE TABLE IF NOT EXISTS public.sx_website_announcement (
 id integer PRIMARY KEY CHECK(id=1),
 text text NOT NULL DEFAULT 'Introducing Edexia. School life, connected.',
 label text NOT NULL DEFAULT 'Explore',url text NOT NULL DEFAULT 'edexia.html',
 visible boolean NOT NULL DEFAULT false,
 updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.sx_website_announcement(id) VALUES(1) ON CONFLICT DO NOTHING;
ALTER TABLE public.sx_website_announcement ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.sx_website_announcement FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.sx_announcement(p_action text,p_data jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE msg text; link_label text; link_url text; result jsonb;
BEGIN
 IF p_action='get' THEN
  RETURN coalesce((SELECT jsonb_build_object('text',text,'label',label,'url',url,'visible',visible) FROM public.sx_website_announcement WHERE id=1 AND visible),'{"visible":false}');
 END IF;
 IF public.ol_owner() IS DISTINCT FROM true THEN RAISE EXCEPTION 'Platform owner only.'; END IF;
 IF p_action='read' THEN
  RETURN (SELECT jsonb_build_object('text',text,'label',label,'url',url,'visible',visible) FROM public.sx_website_announcement WHERE id=1);
 ELSIF p_action='save' THEN
  IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' OR octet_length(p_data::text)>4000 THEN RAISE EXCEPTION 'Invalid announcement.'; END IF;
  msg:=trim(p_data->>'text');link_label:=trim(coalesce(p_data->>'label',''));link_url:=trim(coalesce(p_data->>'url',''));
  IF coalesce(length(msg),0) NOT BETWEEN 1 AND 180 OR length(link_label)>40 OR length(link_url)>500 OR jsonb_typeof(p_data->'visible') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'Check announcement text and visibility.'; END IF;
  IF (link_label='')<>(link_url='') THEN RAISE EXCEPTION 'Fill both link fields or leave both blank.'; END IF;
  IF link_url<>'' AND link_url !~ '^https://[^[:space:]]+$' AND link_url !~ '^[a-zA-Z0-9_-]+\.html([?#][^[:space:]]*)?$' THEN RAISE EXCEPTION 'Use an HTTPS address or a local .html page.'; END IF;
  UPDATE public.sx_website_announcement SET text=msg,label=link_label,url=link_url,visible=(p_data->>'visible')::boolean,updated_at=now() WHERE id=1;
  RETURN '{"saved":true}';
 END IF;
 RAISE EXCEPTION 'Unknown action.';
END $$;
REVOKE ALL ON FUNCTION public.sx_announcement(text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sx_announcement(text,jsonb) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
