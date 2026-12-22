import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  })
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }
  if (req.method !== 'POST') return json({ error: 'Método no permitido' }, 405)

  let createdUserId: string | null = null

  try {
    const authHeader = req.headers.get('Authorization')
    if (!authHeader) return json({ error: 'No autorizado' }, 401)

    const supabaseUrl = Deno.env.get('SUPABASE_URL')
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
    const anonKey = Deno.env.get('SUPABASE_ANON_KEY')
    if (!supabaseUrl || !serviceRoleKey || !anonKey) {
      return json({ error: 'Configuración incompleta del servidor' }, 500)
    }

    const supabaseCaller = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: authHeader } },
    })
    const { data: { user }, error: userError } = await supabaseCaller.auth.getUser()
    if (userError || !user) return json({ error: 'No autenticado' }, 401)

    const { data: profile } = await supabaseCaller
      .from('profiles')
      .select('role, is_active')
      .eq('id', user.id)
      .single()
    if (!profile || !['super_admin', 'admin'].includes(profile.role) || !profile.is_active) {
      return json({ error: 'Sin permisos' }, 403)
    }

    const body = await req.json()
    const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : ''
    const password = typeof body.password === 'string' ? body.password : ''
    const fullName = typeof body.full_name === 'string' ? body.full_name.trim() : ''
    const role = body.role

    if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) {
      return json({ error: 'Correo inválido' }, 400)
    }
    if (password.length < 6 || password.length > 72) {
      return json({ error: 'La contraseña debe tener entre 6 y 72 caracteres' }, 400)
    }
    if (fullName.length < 3 || fullName.length > 50) {
      return json({ error: 'El nombre debe tener entre 3 y 50 caracteres' }, 400)
    }
    if (!['super_admin', 'admin', 'vendedor', 'cliente'].includes(role)) {
      return json({ error: 'Rol inválido' }, 400)
    }
    if (['super_admin', 'admin'].includes(role) && profile.role !== 'super_admin') {
      return json({ error: 'Solo super_admin puede crear administradores' }, 403)
    }

    const supabaseAdmin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    })

    const { data: created, error: createError } = await supabaseAdmin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: { full_name: fullName },
    })
    if (createError || !created.user) {
      return json({ error: createError?.message || 'No se pudo crear el usuario' }, 400)
    }
    createdUserId = created.user.id

    // El trigger handle_new_user() crea el perfil con rol cliente. Aquí se
    // completa el rol solicitado. Si esta actualización falla, se elimina la
    // cuenta recién creada para no dejar un usuario huérfano.
    const { error: updateError } = await supabaseAdmin
      .from('profiles')
      .update({ role, full_name: fullName })
      .eq('id', createdUserId)

    if (updateError) {
      const { error: rollbackError } = await supabaseAdmin.auth.admin.deleteUser(createdUserId)
      if (rollbackError) {
        return json({
          error: 'Se creó la cuenta pero no se pudo asignar el perfil. Contacta al soporte antes de reintentar.',
        }, 500)
      }
      return json({ error: updateError.message }, 400)
    }

    return json({ success: true, user_id: createdUserId })
  } catch (error) {
    if (createdUserId) {
      // No se reintenta a ciegas: si el flujo llegó aquí después de crear la
      // cuenta, se intenta una única compensación.
      try {
        const supabaseUrl = Deno.env.get('SUPABASE_URL')
        const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
        if (supabaseUrl && serviceRoleKey) {
          const admin = createClient(supabaseUrl, serviceRoleKey, {
            auth: { persistSession: false, autoRefreshToken: false },
          })
          await admin.auth.admin.deleteUser(createdUserId)
        }
      } catch (_) {
        // El error original sigue siendo la respuesta útil para diagnóstico.
      }
    }
    console.error('admin-create-user:', error)
    return json({ error: 'Error interno al crear el usuario' }, 500)
  }
})
