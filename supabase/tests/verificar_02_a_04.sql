-- Tiendas Sam's — verificación integral después de aplicar 01, 02, 03 y 04.
-- Es de solo lectura. Todas las filas deben mostrar OK.
-- No comprueba el modo mantenimiento porque el administrador puede desactivarlo
-- después de validar el flujo; debe seguir activo hasta terminar las pruebas.

with checks as (
  select
    1 as orden,
    'Variantes por talla y canjes de gift card creados con RLS' as comprobacion,
    case when
      to_regclass('public.product_variants') is not null
      and to_regclass('public.gift_card_redemptions') is not null
      and (select relrowsecurity from pg_class where oid = 'public.product_variants'::regclass) is true
      and (select relrowsecurity from pg_class where oid = 'public.gift_card_redemptions'::regclass) is true
    then 'OK' else 'FALLA' end as estado

  union all

  select 2,
    'remaining_amount existe, es obligatorio y no permite saldo negativo',
    case when exists (
      select 1
      from information_schema.columns c
      where c.table_schema = 'public'
        and c.table_name = 'gift_cards'
        and c.column_name = 'remaining_amount'
        and c.is_nullable = 'NO'
    )
    and exists (
      select 1 from pg_constraint
      where conrelid = 'public.gift_cards'::regclass
        and conname = 'gift_cards_remaining_amount_check'
    )
    then 'OK' else 'FALLA' end

  union all

  select 3,
    'RPC nuevas habilitadas solo para authenticated',
    case when
      has_function_privilege('authenticated', 'public.create_order_v2(uuid,text,text,text,text,text,text,jsonb,text,jsonb,text,integer,numeric)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.submit_order_payment(uuid,numeric,text,text,text,text)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.review_order_payment(uuid,text,text)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.staff_update_order(uuid,public.order_status)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.staff_update_tracking(uuid,text)', 'EXECUTE')
      and not has_function_privilege('anon', 'public.create_order_v2(uuid,text,text,text,text,text,text,jsonb,text,jsonb,text,integer,numeric)', 'EXECUTE')
      and not has_function_privilege('anon', 'public.submit_order_payment(uuid,numeric,text,text,text,text)', 'EXECUTE')
      and not has_function_privilege('anon', 'public.review_order_payment(uuid,text,text)', 'EXECUTE')
    then 'OK' else 'FALLA' end

  union all

  select 4,
    'Funciones antiguas peligrosas sin EXECUTE para clientes',
    case when
      not has_function_privilege('authenticated', 'public.create_order(text,text,text,text,text,text,jsonb,numeric,jsonb,jsonb,numeric,text,jsonb,text)', 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.cancel_abandoned_orders()', 'EXECUTE')
      and not has_function_privilege('anon', 'public.cancel_abandoned_orders()', 'EXECUTE')
      and case
        when to_regprocedure('public.update_own_profile(text,text)') is null then true
        else not has_function_privilege('authenticated', 'public.update_own_profile(text,text)', 'EXECUTE')
      end
    then 'OK' else 'FALLA' end

  union all

  select 5,
    'Sin escritura directa de clientes en pedidos, ítems y abonos',
    case when
      not has_table_privilege('authenticated', 'public.orders', 'INSERT')
      and not has_table_privilege('authenticated', 'public.orders', 'UPDATE')
      and not has_table_privilege('authenticated', 'public.orders', 'DELETE')
      and not has_table_privilege('authenticated', 'public.order_items', 'INSERT')
      and not has_table_privilege('authenticated', 'public.order_items', 'UPDATE')
      and not has_table_privilege('authenticated', 'public.order_items', 'DELETE')
      and not has_table_privilege('authenticated', 'public.installments', 'INSERT')
      and not has_table_privilege('authenticated', 'public.installments', 'UPDATE')
      and not has_table_privilege('authenticated', 'public.installments', 'DELETE')
    then 'OK' else 'FALLA' end

  union all

  select 6,
    'Tablas sensibles con RLS habilitado',
    case when not exists (
      select 1
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public'
        and c.relkind = 'r'
        and c.relname in (
          'profiles','orders','order_items','installments','gift_cards',
          'product_variants','gift_card_redemptions','site_config','coupons'
        )
        and c.relrowsecurity is false
    )
    then 'OK' else 'FALLA' end

  union all

  select 7,
    'Ya no quedan políticas basadas en private.is_staff en public o Storage',
    case when not exists (
      select 1 from pg_policies
      where schemaname in ('public', 'storage')
        and (
          coalesce(qual, '') ilike '%private.is_staff%'
          or coalesce(with_check, '') ilike '%private.is_staff%'
        )
    )
    then 'OK' else 'FALLA' end

  union all

  select 8,
    'El vendedor no tiene privilegios de escritura directa en catálogo',
    case when
      has_table_privilege('authenticated', 'public.products', 'UPDATE')
      and not exists (
        select 1 from pg_policies
        where schemaname = 'public'
          and tablename = 'products'
          and cmd in ('ALL', 'UPDATE', 'INSERT', 'DELETE')
          and (coalesce(qual, '') || ' ' || coalesce(with_check, '')) not ilike '%app_private.is_admin%'
      )
    then 'OK' else 'FALLA' end

  union all

  select 9,
    'Funciones auxiliares de autorización creadas',
    case when to_regprocedure('app_private.is_admin()') is not null
      and to_regprocedure('app_private.is_seller_area()') is not null
      and to_regprocedure('app_private.is_super_admin()') is not null
    then 'OK' else 'FALLA' end

  union all

  select 10,
    'RPC de perfil actualizada para recibir dirección',
    case when to_regprocedure('public.update_own_profile(text,text,text)') is not null
    then 'OK' else 'FALLA' end

  union all

  select 11,
    'El bucket receipts sigue siendo privado',
    case when (select public from storage.buckets where id = 'receipts') is false
    then 'OK' else 'FALLA' end

  union all

  select 12,
    'La función pública antigua de cancelación no está programada como RPC web',
    case when
      not has_function_privilege('anon', 'public.cancel_abandoned_orders()', 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.cancel_abandoned_orders()', 'EXECUTE')
    then 'OK' else 'FALLA' end
)
select orden, comprobacion, estado
from checks
order by orden;
