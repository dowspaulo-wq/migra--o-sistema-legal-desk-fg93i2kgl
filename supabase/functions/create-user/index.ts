import 'jsr:@supabase/functions-js/edge-runtime.d.ts'
import { createClient } from 'npm:@supabase/supabase-js@2'
import { corsHeaders } from '../_shared/cors.ts'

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

    if (!supabaseUrl || !serviceRoleKey) {
      return new Response(
        JSON.stringify({
          error:
            'Configuração do servidor ausente: a chave service_role não está definida nas variáveis de ambiente da Edge Function.',
        }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 500 },
      )
    }

    // Cliente admin (bypass de RLS) apenas para a chamada de criação do usuário.
    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    })

    const { email, password, name, role, canViewFinance, color } = await req.json()

    if (!email || !password) {
      return new Response(JSON.stringify({ error: 'E-mail e senha são obrigatórios.' }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 400,
      })
    }
    if (typeof password !== 'string' || password.length < 6) {
      return new Response(JSON.stringify({ error: 'A senha deve ter no mínimo 6 caracteres.' }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 400,
      })
    }

    // Admin API: cria o usuário já confirmado, sem enviar e-mail de convite.
    const { data, error } = await adminClient.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: {
        name: name || email.split('@')[0],
        role: role || 'User',
        canViewFinance: canViewFinance === true,
        color: color || '#3b82f6',
        is_active: true,
      },
    })

    if (error) {
      // Traduz erros comuns do GoTrue para mensagens que o usuário entende.
      let message = error.message
      const lower = message.toLowerCase()
      if (lower.includes('already been registered') || lower.includes('already exists')) {
        message = 'Já existe um usuário cadastrado com este e-mail.'
      } else if (lower.includes('invalid') && lower.includes('email')) {
        message = 'E-mail inválido. Verifique o endereço digitado.'
      } else if (lower.includes('password')) {
        message = 'Senha rejeitada: verifique o mínimo de caracteres exigido pelo servidor.'
      } else if (lower.includes('rate limit')) {
        message = 'Muitas tentativas em pouco tempo. Aguarde alguns minutos e tente novamente.'
      } else {
        message = `O servidor de autenticação recusou o cadastro: ${message}`
      }
      return new Response(JSON.stringify({ error: message }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 400,
      })
    }

    // O trigger handle_new_user cria o profile; buscamos ele pelo e-mail
    // (o auth admin não retorna o profile).
    const { data: profile } = await adminClient
      .from('profiles')
      .select('*')
      .eq('email', email)
      .maybeSingle()

    return new Response(JSON.stringify({ user: data.user, profile: profile ?? null }), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      status: 200,
    })
  } catch (error: any) {
    return new Response(
      JSON.stringify({
        error:
          error?.message ||
          'Erro inesperado ao criar o usuário. Verifique os logs da Edge Function.',
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 400 },
    )
  }
})
