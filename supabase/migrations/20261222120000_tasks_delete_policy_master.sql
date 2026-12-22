-- Exclusão de cases, clients e tasks: as policies antigas liberavam DELETE apenas
-- para role = 'Admin'. O Master (Douglas, role 'Master') excluía 0 linhas sem erro,
-- o app removia o item localmente e ele voltava ao recarregar.
-- Passa a liberar Master, Admin (como antes) e quem tem a permissão granular delete_records.

CREATE OR REPLACE FUNCTION public.can_delete_records_row()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND (
        p.role IN ('Master', 'Admin')
        OR COALESCE((p.permissions ->> 'delete_records')::boolean, false)
      )
  );
$$;

REVOKE ALL ON FUNCTION public.can_delete_records_row() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_delete_records_row() TO authenticated;

DROP POLICY IF EXISTS authenticated_delete_tasks ON public.tasks;
DROP POLICY IF EXISTS authenticated_delete_cases ON public.cases;
DROP POLICY IF EXISTS authenticated_delete_clients ON public.clients;

CREATE POLICY authenticated_delete_tasks ON public.tasks
  FOR DELETE TO authenticated
  USING (public.can_delete_records_row());

CREATE POLICY authenticated_delete_cases ON public.cases
  FOR DELETE TO authenticated
  USING (public.can_delete_records_row());

CREATE POLICY authenticated_delete_clients ON public.clients
  FOR DELETE TO authenticated
  USING (public.can_delete_records_row());
