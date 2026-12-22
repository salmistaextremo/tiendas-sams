-- Tiendas Sam's — verificación de la migración 01 de contención.
-- Ejecutar después de aplicar 20261221_01_contencion_critica.sql.
-- Es de solo lectura. Todas las filas deben decir OK.

with checks as (
  select
    1 as orden,
    'create_order y cancel_abandoned_orders sin EXECUTE para clientes' as comprobacion,
    case
      when not exists (
        select 1
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.proname in ('create_order', 'cancel_abandoned_orders')
          and (
            has_function_privilege('anon', p.oid, 'EXECUTE')
            or has_function_privilege('authenticated', p.oid, 'EXECUTE')
          )
      )
      then 'OK' else 'FALLA'
    end as estado

  union all

  select
    2,
    'Sin políticas INSERT directas en orders, order_items e installments',
    case
      when not exists (
        select 1
        from pg_policies
        where schemaname = 'public'
          and tablename in ('orders', 'order_items', 'installments')
          and cmd = 'INSERT'
      )
      then 'OK' else 'FALLA'
    end

  union all

  select
    3,
    'Reseñas y solicitudes nuevas quedan pendientes',
    case
      when exists (
        select 1 from pg_policies
        where schemaname = 'public'
          and tablename = 'reviews'
          and policyname = 'reviews_insert_own_pending'
      )
      and exists (
        select 1 from pg_policies
        where schemaname = 'public'
          and tablename = 'upgrade_requests'
          and policyname = 'upgrade_requests_insert_own_pending'
      )
      and not exists (
        select 1 from pg_policies
        where schemaname = 'public'
          and (
            policyname in ('Users can insert own reviews', 'reviews_insert_auth',
                           'Solicitudes: Crear propia', 'upgrade_requests_insert_own')
          )
      )
      then 'OK' else 'FALLA'
    end

  union all

  select
    4,
    'Política antigua de edición libre del perfil retirada',
    case
      when not exists (
        select 1 from pg_policies
        where schemaname = 'public'
          and tablename = 'profiles'
          and policyname = 'Users can update own profile'
      )
      then 'OK' else 'FALLA'
    end

  union all

  select
    5,
    'Imágenes de producto sin escritura abierta a cualquier autenticado',
    case
      when not exists (
        select 1 from pg_policies
        where schemaname = 'storage'
          and tablename = 'objects'
          and policyname in ('Admin Delete Access', 'Admin Insert Access', 'Admin Update Access')
      )
      then 'OK' else 'FALLA'
    end

  union all

  select
    6,
    'Comprobantes: una sola política INSERT propia y sin UPDATE/DELETE del dueño',
    case
      when (
        select count(*) from pg_policies
        where schemaname = 'storage'
          and tablename = 'objects'
          and cmd = 'INSERT'
          and (qual ilike '%receipts%' or with_check ilike '%receipts%')
      ) = 1
      and not exists (
        select 1 from pg_policies
        where schemaname = 'storage'
          and tablename = 'objects'
          and cmd in ('UPDATE', 'DELETE')
          and (qual ilike '%receipts%' or with_check ilike '%receipts%')
      )
      then 'OK' else 'FALLA'
    end

  union all

  select
    7,
    'Límite de 5 MB y MIME de imagen configurados en los tres buckets',
    case
      when (
        select count(*) from storage.buckets
        where id in ('receipts', 'product-images', 'brand-assets')
          and file_size_limit = 5242880
          and allowed_mime_types @> array['image/jpeg', 'image/png']
      ) = 3
      then 'OK' else 'FALLA'
    end

  union all

  select
    8,
    'Catálogo público deja de exponer productos inactivos',
    case
      when not exists (
        select 1 from pg_policies
        where schemaname = 'public'
          and tablename = 'products'
          and policyname in ('Productos: Lectura pública', 'Public read products')
      )
      then 'OK' else 'FALLA'
    end
)
select orden, comprobacion, estado
from checks
order by orden;
