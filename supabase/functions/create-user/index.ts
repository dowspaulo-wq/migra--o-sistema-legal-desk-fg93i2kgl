import 'jsr:@supabase/functions-js/edge-runtime.d.ts'
import { createClient } from 'npm:@supabase/supabase-js@2'
import { corsHeaders } from '../_shared/cors.ts'

// Todos os caminhos de recusa devolvem JSON com mensagem específica em
// português — o frontend (Settings.tsx) lê body.error e exibe no toast.

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    status,
  })
}

// Códigos de erro padronizados que o frontend reconhece:
//  - SESSION_EXPIRED: JWT ausente, malformado ou expirado -> pede novo login
//  - FORBIDDEN: autenticado, mas não é Admin
//  - VALIDATION_ERROR / EMAIL_ALREADY_EXISTS / SERVER_CONFIG_ERROR / AUTH_ERROR
interface Rejection {
  status: number
  code: string
  message: string
}

function reject(r: Rejection): Response {
  return json({ error: r.message, code: r.code }, r.status)
}

async function requireAdminCaller(
  req: Request,
  supabaseUrl: string,
  anonKey: string,
): Promise<{ ok: true; userId: string } | { ok: false; response: Response }> {
  const authHeader = req.headers.get('Authorization') || ''
  if (!authHeader.toLowerCase().startsWith('bearer ')) {
    return {
      ok: false,
      response: reject({
        status: 401,
        code: 'SESSION_EXPIRED',
        message:
          'Sua sessão expirou ou você não está autenticado. Faça login novamente para cadastrar usuários.',
      }),
    }
  }

  const token = authHeader.slice(7).trim()
  if (!token) {
    return {
      ok: false,
      response: reject({
        status: 401,
        code: 'SESSION_EXPIRED',
        message:
          'Sua sessão expirou ou você não está autenticado. Faça login novamente para cadastrar usuários.',
      }),
    }
  }

  // Valida o JWT de verdade contra o GoTrue (funciona com token expirado:
  // getUser() devolve erro em vez de confiar no payload local).
  const authClient = createClient(supabaseUrl, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false },
    global: { headers: { Authorization: authHeader } },
  })
  const { data, error } = await authClient.auth.getUser(token)

  if (error || !data?.user) {
    return {
      ok: false,
      response: reject({
        status: 401,
        code: 'SESSION_EXPIRED',
        message:
          'Sua sessão expirou. Por segurança, faça login novamente e repita o cadastro do usuário.',
      }),
    }
  }

  // Confere o papel do chamador direto na tabela de profiles (fonte da verdade
  // para permissões do app; user_metadata pode estar desatualizado).
  const adminClient = createClient(supabaseUrl, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false },
    global: { headers: { Authorization: authHeader } },
  })
  const { data: callerProfile } = await adminClient
    .from('profiles')
    .select('role, is_active')
    .eq('id', data.user.id)
    .maybeSingle()

  if (!callerProfile || callerProfile.is_active === false) {
    return {
      ok: false,
      response: reject({
        status: 403,
        code: 'FORBIDDEN',
        message:
          'Somente administradores ativos podem cadastrar usuários. Faça login com uma conta de administrador.',
      }),
    }
  }

  const role = String(callerProfile.role || '').toLowerCase()
  if (role !== 'admin' && role !== 'adm') {
    return {
      ok: false,
      response: reject({
        status: 403,
        code: 'FORBIDDEN',
        message: 'Somente administradores podem cadastrar novos usuários.',
      }),
    }
  }

  return { ok: true, userId: data.user.id }
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  try {
    const supabaseUrl = Deno.env.get('SUPABASE_URL')
    // A service role key é necessária: apenas a Admin API do GoTrue consegue
    // criar usuários já confirmados (email_confirm = true), sem depender de
    // e-mail de confirmação/SMTP no servidor.
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
    const anonKey = Deno.env.get('SUPABASE_ANON_KEY') ?? serviceRoleKey ?? ''

    if (!supabaseUrl || !serviceRoleKey) {
      console.error('[create-user] SUPABASE_URL ou SUPABASE_SERVICE_ROLE_KEY ausentes')
      return reject({
        status: 500,
        code: 'SERVER_CONFIG_ERROR',
        message:
          'Configuração do servidor ausente: a chave service_role não está definida nas variáveis de ambiente da Edge Function. Contate o administrador do sistema.',
      })
    }

    // 1. Autenticação e autorização do chamador (antes de qualquer escrita).
    const caller = await requireAdminCaller(req, supabaseUrl, anonKey)
    if (!caller.ok) {
      return caller.response
    }

    // Cliente admin (bypass de RLS) apenas para a chamada de criação do usuário.
    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    })

    // 2. Corpo da requisição.
    let body: any
    try {
      body = await req.json()
    } catch {
      return reject({
        status: 400,
        code: 'VALIDATION_ERROR',
        message: 'Corpo da requisição inválido (JSON malformado).',
      })
    }

    const { email, password, name, role, canViewFinance, color } = body ?? {}

    // 3. Validações.
    if (!email || !password) {
      return reject({
        status: 400,
        code: 'VALIDATION_ERROR',
        message: 'Nome, e-mail e senha são obrigatórios para cadastrar o usuário.',
      })
    }
    if (typeof password !== 'string' || password.length < 6) {
      return reject({
        status: 400,
        code: 'VALIDATION_ERROR',
        message: 'A senha deve ter no mínimo 6 caracteres.',
      })
    }
    if (typeof email !== 'string' || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      return reject({
        status: 400,
        code: 'VALIDATION_ERROR',
        message: 'E-mail inválido. Verifique o endereço digitado.',
      })
    }
    // GoTrue normaliza para minúsculas; normalizamos antes para que a busca
    // de duplicidade e do profile encontrem o registro certo.
    const normalizedEmail = email.toLowerCase()

    // 4. Criação via Admin API: usuário já confirmado, sem e-mail de convite.
    const { data, error } = await adminClient.auth.admin.createUser({
      email: normalizedEmail,
      password,
      email_confirm: true,
      user_metadata: {
        name: name || normalizedEmail.split('@')[0],
        role: role === 'Admin' ? 'Admin' : 'User',
        canViewFinance: canViewFinance === true,
        color: color || '#3b82f6',
        is_active: true,
      },
    })

    if (error) {
      console.error(
        '[create-user] GoTrue recusou o cadastro:',
        JSON.stringify({
          status: error.status,
          name: error.name,
          message: error.message,
        }),
      )
      // Traduz erros comuns do GoTrue para mensagens que o usuário entende.
      let message = error.message
      const lower = message.toLowerCase()
      if (lower.includes('already been registered') || lower.includes('already exists')) {
        return reject({
          status: 409,
          code: 'EMAIL_ALREADY_EXISTS',
          message: 'Já existe um usuário cadastrado com este e-mail.',
        })
      }
      if (lower.includes('invalid') && lower.includes('email')) {
        message = 'E-mail inválido. Verifique o endereço digitado.'
      } else if (lower.includes('password')) {
        message =
          'Senha rejeitada pelo servidor: verifique o número mínimo de caracteres exigido (atualmente 6).'
      } else if (lower.includes('rate limit')) {
        message = 'Muitas tentativas em pouco tempo. Aguarde alguns minutos e tente novamente.'
      } else {
        message = `O servidor de autenticação recusou o cadastro: ${message}`
      }
      return reject({ status: 400, code: 'AUTH_ERROR', message })
    }

    // 5. O trigger handle_new_user cria o profile; buscamos ele pelo e-mail
    // (o auth admin não retorna o profile).
    const { data: profile, error: profileError } = await adminClient
      .from('profiles')
      .select('*')
      .eq('email', normalizedEmail)
      .maybeSingle()

    if (profileError) {
      console.error('[create-user] Falha ao buscar profile recém-criado:', profileError.message)
    }

    if (!profile) {
      // Fallback: se o trigger falhou (permissão do role do Postgres, trigger
      // desativado etc.), criamos o profile manualmente com a service role.
      console.warn('[create-user] Profile não encontrado após criação; inserindo fallback')
      const { data: inserted, error: insertError } = await adminClient
        .from('profiles')
        .insert({
          id: data.user.id,
          email: normalizedEmail,
          name: name || normalizedEmail.split('@')[0],
          role: role === 'Admin' ? 'Admin' : 'User',
          canViewFinance: canViewFinance === true,
          color: color || '#3b82f6',
          is_active: true,
        })
        .select('*')
        .single()

      if (insertError) {
        console.error('[create-user] Fallback de profile também falhou:', insertError.message)
        return json(
          {
            user: data.user,
            profile: null,
            warning:
              'O usuário foi criado na autenticação, mas o perfil não pôde ser registrado automaticamente. Atualize a página; se não aparecer, contate o administrador.',
          },
          200,
        )
      }

      return json({ user: data.user, profile: inserted }, 200)
    }

    return json({ user: data.user, profile }, 200)
  } catch (error: any) {
    console.error('[create-user] Erro inesperado:', error?.message, error?.stack)
    return reject({
      status: 500,
      code: 'AUTH_ERROR',
      message: error?.message || 'Erro inesperado ao criar o usuário. Tente novamente.',
    })
  }
})
