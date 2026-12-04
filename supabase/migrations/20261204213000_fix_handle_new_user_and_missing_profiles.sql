-- Defesa em profundidade para o cadastro de usuários (bug 0.0.701/0.0.702):
-- 1. O trigger handle_new_user passa a retornar NULL (idempotente e sem erro
--    para a Admin API) quando o profile já existe — evita que uma condição de
--    corrida derrube a criação do usuário com erro 500.
-- 2. Permissão de EXECUTE explícita para os papéis usados pelo GoTrue/PostgREST
--    (security definer sem grant pode falhar dependendo do caminho de execução).
-- 3. Reparo: cria o profile de qualquer usuário de auth que ficou sem profile
--    (ex.: cadastros que falharam antes desta correção) — não altera dados de
--    usuários existentes, apenas completa o que falta.

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
  -- Idempotente: se o profile já existe (condição de corrida com a leitura
  -- do próprio criador), não faz nada e não interrompe a criação do usuário.
  IF EXISTS (SELECT 1 FROM public.profiles WHERE id = NEW.id) THEN
    RETURN NULL;
  END IF;

  INSERT INTO public.profiles (id, email, name, role, "canViewFinance", color, is_active)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'name', 'Usuário'),
    COALESCE(NEW.raw_user_meta_data->>'role', 'User'),
    COALESCE((NEW.raw_user_meta_data->>'canViewFinance')::boolean, false),
    COALESCE(NEW.raw_user_meta_data->>'color', '#3b82f6'),
    COALESCE((NEW.raw_user_meta_data->>'is_active')::boolean, true)
  );
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.handle_new_user() TO supabase_auth_admin, service_role, authenticated, anon;

-- Reparo pontual: usuários de autenticação sem profile correspondente.
-- INSERT ... ON CONFLICT (id) DO NOTHING — nunca altera linha existente.
INSERT INTO public.profiles (id, email, name, role, "canViewFinance", color, is_active)
SELECT
  u.id,
  u.email,
  COALESCE(u.raw_user_meta_data->>'name', split_part(u.email, '@', 1), 'Usuário'),
  COALESCE(u.raw_user_meta_data->>'role', 'User'),
  COALESCE((u.raw_user_meta_data->>'canViewFinance')::boolean, false),
  COALESCE(u.raw_user_meta_data->>'color', '#3b82f6'),
  COALESCE((u.raw_user_meta_data->>'is_active')::boolean, true)
FROM auth.users u
WHERE NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = u.id)
ON CONFLICT (id) DO NOTHING;
