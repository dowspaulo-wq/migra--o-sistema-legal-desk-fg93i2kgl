-- Rastro de auditoria ("assinatura") das tarefas: toda criação/edição de tarefa
-- e de seus lançamentos de descrição fica registrada automaticamente com
-- usuário executante, data/hora e o que mudou (valor anterior → novo).

CREATE TABLE IF NOT EXISTS public.task_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  task_id uuid NOT NULL REFERENCES public.tasks(id) ON DELETE CASCADE,
  action text NOT NULL CHECK (action IN ('create', 'update', 'delete', 'entry_create', 'entry_update', 'entry_delete')),
  executed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  executed_by_name text,
  executed_by_email text,
  executed_at timestamptz NOT NULL DEFAULT now(),
  changes jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_task_audit_task ON public.task_audit (task_id, executed_at);

-- Impede qualquer UPDATE/DELETE na auditoria: os registros são imutáveis no banco.
CREATE OR REPLACE FUNCTION public.fn_task_audit_immutable()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  RAISE EXCEPTION 'task_audit: registros de auditoria sao imutaveis';
END;
$$;

DROP TRIGGER IF EXISTS trg_task_audit_immutable ON public.task_audit;
CREATE TRIGGER trg_task_audit_immutable
  BEFORE UPDATE OR DELETE ON public.task_audit
  FOR EACH ROW EXECUTE FUNCTION public.fn_task_audit_immutable();

-- Monta a lista de diferenças (campo, anterior → novo) entre duas versões da tarefa.
CREATE OR REPLACE FUNCTION public.fn_task_audit_diff(
  p_old jsonb,
  p_new jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_keys text;
  v_key text;
  v_old_val text;
  v_new_val text;
  v_changes jsonb := '[]'::jsonb;
BEGIN
  FOREACH v_key IN ARRAY ARRAY(
    SELECT k FROM (
      SELECT jsonb_object_keys(p_old) AS k
      UNION
      SELECT jsonb_object_keys(p_new)
    ) s
    WHERE k NOT IN (
      'id', 'created_at', 'updated_at', 'updatedAt',
      '_previousStatus', 'feeConfig', 'isNew', 'table'
    )
  ) LOOP
    v_old_val := p_old ->> v_key;
    v_new_val := p_new ->> v_key;
    IF COALESCE(v_old_val, '') IS DISTINCT FROM COALESCE(v_new_val, '') THEN
      v_changes := v_changes || jsonb_build_object(
        'field', v_key,
        'from', p_old -> v_key,
        'to', p_new -> v_key,
        'fromText', v_old_val,
        'toText', v_new_val
      );
    END IF;
  END LOOP;

  RETURN v_changes;
END;
$$;

-- Registra o evento de auditoria (create/update/delete) de tarefa e dos lançamentos.
CREATE OR REPLACE FUNCTION public.fn_task_audit_log()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_name text;
  v_email text;
  v_action text;
  v_task_id uuid;
  v_changes jsonb := '[]'::jsonb;
BEGIN
  IF v_user IS NOT NULL THEN
    SELECT name, email INTO v_name, v_email
      FROM public.profiles WHERE id = v_user;
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_action := 'create';
    v_task_id := NEW.id;
    v_changes := jsonb_build_array(
      jsonb_build_object(
        'field', 'task',
        'from', NULL,
        'to', jsonb_build_object(
          'title', NEW.title,
          'status', NEW.status,
          'priority', NEW.priority,
          'type', NEW.type,
          'dueDate', NEW."dueDate"
        ),
        'fromText', NULL,
        'toText', 'criada'
      )
    );
  ELSIF TG_OP = 'UPDATE' THEN
    v_action := 'update';
    v_task_id := NEW.id;
    v_changes := public.fn_task_audit_diff(to_jsonb(OLD), to_jsonb(NEW));
    IF jsonb_array_length(v_changes) = 0 THEN
      RETURN NEW;
    END IF;
  ELSE
    v_action := 'delete';
    v_task_id := OLD.id;
    v_changes := jsonb_build_array(
      jsonb_build_object(
        'field', 'task',
        'from', jsonb_build_object('title', OLD.title),
        'to', NULL,
        'fromText', 'excluída',
        'toText', NULL
      )
    );
  END IF;

  INSERT INTO public.task_audit (
    task_id, action, executed_by, executed_by_name, executed_by_email, executed_at, changes
  ) VALUES (
    v_task_id,
    v_action,
    v_user,
    COALESCE(v_name, 'Usuário'),
    v_email,
    now(),
    v_changes
  );

  RETURN COALESCE(NEW, OLD);
END;
$$;

-- Eventos dos lançamentos de descrição (entrada/edição/exclusão) entram no mesmo histórico.
CREATE OR REPLACE FUNCTION public.fn_task_audit_log_entries()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_name text;
  v_email text;
  v_action text;
  v_changes jsonb := '[]'::jsonb;
BEGIN
  IF v_user IS NOT NULL THEN
    SELECT name, email INTO v_name, v_email
      FROM public.profiles WHERE id = v_user;
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_action := 'entry_create';
    v_changes := jsonb_build_array(
      jsonb_build_object('field', 'descricao', 'toText', 'lançamento adicionado')
    );
  ELSIF TG_OP = 'UPDATE' THEN
    v_action := 'entry_update';
    v_changes := jsonb_build_array(
      jsonb_build_object(
        'field', 'descricao',
        'fromText', OLD.content,
        'toText', NEW.content
      )
    );
  ELSE
    v_action := 'entry_delete';
    v_changes := jsonb_build_array(
      jsonb_build_object('field', 'descricao', 'fromText', OLD.content)
    );
  END IF;

  INSERT INTO public.task_audit (
    task_id, action, executed_by, executed_by_name, executed_by_email, executed_at, changes
  ) VALUES (
    COALESCE(NEW.task_id, OLD.task_id),
    v_action,
    v_user,
    COALESCE(v_name, 'Usuário'),
    v_email,
    now(),
    v_changes
  );

  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_task_audit_tasks ON public.tasks;
CREATE TRIGGER trg_task_audit_tasks
  AFTER INSERT OR UPDATE OR DELETE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.fn_task_audit_log();

-- Lançamentos de descrição também ficam no histórico (entrada, edição e exclusão).
-- A função é SECURITY DEFINER para gravar mesmo com RLS só de leitura na task_audit.
DROP TRIGGER IF EXISTS trg_task_audit_task_desc_entries ON public.task_description_entries;
CREATE TRIGGER trg_task_audit_task_desc_entries
  AFTER INSERT OR UPDATE OR DELETE ON public.task_description_entries
  FOR EACH ROW EXECUTE FUNCTION public.fn_task_audit_log_entries();

-- Exceção de imutabilidade: session_role 'service_role' (usado pelos jobs de
-- backup/restauração do VPS) pode apagar registros junto com a tarefa.
DROP POLICY IF EXISTS "service_role_delete_task_audit" ON public.task_audit;
CREATE POLICY "service_role_delete_task_audit" ON public.task_audit
  FOR DELETE TO service_role USING (true);

-- RLS coerente com as demais tabelas: autenticados leem; inserção somente
-- pelo trigger (SECURITY DEFINER); ninguém altera ou apaga pela interface.
ALTER TABLE public.task_audit ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "authenticated_select_task_audit" ON public.task_audit;
CREATE POLICY "authenticated_select_task_audit" ON public.task_audit
  FOR SELECT TO authenticated USING (true);
