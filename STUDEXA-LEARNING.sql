-- Run after the existing OneHome update and STUDEXA-SETUP.sql.
-- Preserves all existing accounts, tasks, progress and historical awards.
BEGIN;
CREATE TABLE IF NOT EXISTS public.sx_work_tasks(task_id uuid PRIMARY KEY REFERENCES public.oh2_tasks(id) ON DELETE CASCADE);
ALTER TABLE public.sx_work_tasks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.sx_work_tasks FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.sx_learning_write() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF current_setting('studexa.point_free',true)='on' THEN
  IF TG_TABLE_NAME='oh2_awards' THEN RETURN NULL; END IF;
  IF TG_TABLE_NAME='oh2_tasks' THEN INSERT INTO public.sx_work_tasks VALUES(NEW.id) ON CONFLICT DO NOTHING; END IF;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.sx_learning_write() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS sx_no_awards ON public.oh2_awards;
CREATE TRIGGER sx_no_awards BEFORE INSERT ON public.oh2_awards FOR EACH ROW EXECUTE FUNCTION public.sx_learning_write();
DROP TRIGGER IF EXISTS sx_completion_tasks ON public.oh2_tasks;
CREATE TRIGGER sx_completion_tasks AFTER INSERT ON public.oh2_tasks FOR EACH ROW EXECUTE FUNCTION public.sx_learning_write();
CREATE OR REPLACE FUNCTION public.sx_learning(p_slug text,p_action text,p_data jsonb DEFAULT '{}',p_code text DEFAULT '') RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE answer jsonb; previous text:=current_setting('studexa.point_free',true);
BEGIN
 IF p_action=ANY(ARRAY['wallet','buy','equip','save_points','advent','advent_claim','buddy_name','buddy_joke','buddy_trick','buddy_feed','pass_request']) THEN RAISE EXCEPTION 'Rewards and points are not part of Studexa.'; END IF;
 PERFORM set_config('studexa.point_free','on',true);
 -- Keep the existing RPC's school, role, invitation and student-code checks.
 -- The legacy positive integer remains an internal schema compatibility value.
 IF p_action IN ('task','task_batch') THEN p_data:=p_data||'{"points":5}'::jsonb; END IF;
 answer:=public.oh2_call(p_slug,p_action,p_data,p_code);
 IF p_action IN ('student','staff') THEN
  answer:=jsonb_set(answer,'{tasks}',coalesce((SELECT jsonb_agg(t||jsonb_build_object('sx_completion',EXISTS(SELECT 1 FROM public.sx_work_tasks x WHERE x.task_id=(t->>'id')::uuid))) FROM jsonb_array_elements(answer->'tasks') t),'[]'::jsonb));
  answer:=jsonb_set(answer,'{progress}',coalesce((SELECT jsonb_agg(CASE WHEN c.kind='book' THEN jsonb_set(p,'{data,sx_checks}',to_jsonb(CASE WHEN c.data->>'long'='true' THEN (SELECT count(*) FROM (SELECT q.value->>'checkpoint' FROM jsonb_array_elements(c.data->'questions') WITH ORDINALITY q(value,n) GROUP BY q.value->>'checkpoint' HAVING bool_and(coalesce(p->'data'->'correct'->>((q.n-1)::text),'false')='true')) checks) ELSE CASE WHEN p->'data'->>'complete'='true' THEN 1 ELSE 0 END END)) ELSE p END) FROM jsonb_array_elements(answer->'progress') p LEFT JOIN public.oh2_content c ON c.id=p->>'id'),'[]'::jsonb));
 END IF;
 PERFORM set_config('studexa.point_free',coalesce(previous,''),true);
 RETURN answer;
END $$;
REVOKE ALL ON FUNCTION public.sx_learning(text,text,jsonb,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sx_learning(text,text,jsonb,text) TO anon,authenticated;
COMMIT;
