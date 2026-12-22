-- Tiendas Sam's — migración 01: contención crítica
-- Fecha: 2026-12-21
--
-- OBJETIVO
-- Cerrar los accesos que permiten a un cliente autenticado:
--   * insertar pedidos, ítems o abonos directamente por la API;
--   * acreditar un abono falso con method = 'gift_card';
--   * modificar su rol/estado mediante una política antigua de perfiles;
--   * autoaprobar reseñas o solicitudes de vendedor;
--   * manipular imágenes de producto o comprobantes ajenos.
--
-- EFECTO TEMPORAL ACEPTADO
-- Se revoca EXECUTE de create_order() para clientes y se retiran las
-- políticas de inserción directa de abonos. Hasta aplicar la migración 02:
--   * el checkout no podrá crear pedidos;
--   * el portal no podrá registrar abonos parciales.
-- Las lecturas, el catálogo y el acceso al panel siguen funcionando.
-- NO ejecutar a medias: todo el archivo está dentro de una transacción.

begin;

-- ---------------------------------------------------------------------------
-- 1. Cancelación de pedidos abandonados: una sola devolución de stock
-- ---------------------------------------------------------------------------
-- La versión anterior sumaba stock manualmente y después el trigger
-- restore_stock_on_cancel() volvía a sumarlo (doble devolución).
-- Además, cualquier rol podía ejecutarla por RPC.

create or replace function public.cancel_abandoned_orders()
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  update public.orders
     set status = 'cancelado'
   where status = 'pendiente'
     and created_at < now() - interval '2 hours';
end;
$function$;

revoke execute on function public.cancel_abandoned_orders()
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Pausar temporalmente las RPC de creación mientras se reescriben
-- ---------------------------------------------------------------------------
-- create_order() tiene fallos críticos confirmados:
--   * no agrega líneas repetidas del mismo producto antes de validar stock;
--   * cuenta dos veces una gift card repetida en p_gift_card_ids;
--   * acepta abonos negativos en la suma de validación y luego inserta
--     únicamente los positivos, permitiendo superar el saldo;
--   * confía en payment_plan_details enviado por el cliente.
-- La migración 02 reemplaza la función y vuelve a conceder EXECUTE solo a
-- usuarios autenticados. Hasta entonces las ventas quedan pausadas.

revoke execute on function public.create_order(
  text, text, text, text, text, text, jsonb, numeric,
  jsonb, jsonb, numeric, text, jsonb, text
) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Retirar todas las inserciones directas de clientes y personal
-- ---------------------------------------------------------------------------
-- Las RPC SECURITY DEFINER de la migración 02 serán la única vía de escritura.
-- El personal tampoco inserta pedidos, ítems ni abonos directamente desde
-- el panel actual.

drop policy if exists "Crear pedidos solo autenticados" on public.orders;
drop policy if exists "Pedidos: Crear propio" on public.orders;
drop policy if exists "Users can insert own orders" on public.orders;
drop policy if exists "orders_insert_staff" on public.orders;

drop policy if exists "Items: Insertar en pedido propio" on public.order_items;
drop policy if exists "Users can insert own order items" on public.order_items;
drop policy if exists "order_items_insert_staff" on public.order_items;

drop policy if exists "Abonos: Insertar propio pendiente" on public.installments;
drop policy if exists "Users can insert own installments" on public.installments;
drop policy if exists "installments_insert_own" on public.installments;
drop policy if exists "installments_insert_staff" on public.installments;

-- ---------------------------------------------------------------------------
-- 4. Perfiles: eliminar la política antigua que permitía cambiar cualquier columna
-- ---------------------------------------------------------------------------
-- La política nueva profiles_update_own_basic sigue vigente y exige que
-- role e is_active no cambien. Los triggers private de rol no se tocan aquí.

drop policy if exists "Users can update own profile" on public.profiles;

-- ---------------------------------------------------------------------------
-- 5. Reseñas y solicitudes de ascenso: impedir autoaprobación desde el INSERT
-- ---------------------------------------------------------------------------

drop policy if exists "Users can insert own reviews" on public.reviews;
drop policy if exists "reviews_insert_auth" on public.reviews;

create policy "reviews_insert_own_pending"
  on public.reviews
  for insert
  to authenticated
  with check (
    user_id = (select auth.uid())
    and is_approved = false
  );

drop policy if exists "Solicitudes: Crear propia" on public.upgrade_requests;
drop policy if exists "upgrade_requests_insert_own" on public.upgrade_requests;

create policy "upgrade_requests_insert_own_pending"
  on public.upgrade_requests
  for insert
  to authenticated
  with check (
    user_id = (select auth.uid())
    and status = 'pendiente'
  );

-- ---------------------------------------------------------------------------
-- 6. Productos inactivos: que la lectura pública respete is_active
-- ---------------------------------------------------------------------------
-- Existían dos políticas públicas con USING (true) que anulaban por OR a
-- products_select_public_active. Se retiran las amplias y queda la condicional.

drop policy if exists "Productos: Lectura pública" on public.products;
drop policy if exists "Public read products" on public.products;

-- ---------------------------------------------------------------------------
-- 7. Storage: cerrar escritura de imágenes por cualquier autenticado
-- ---------------------------------------------------------------------------
-- Las políticas correctas basadas en private.is_staff() quedan vigentes.
-- La separación fina vendedor/admin se hará en la migración de permisos.

drop policy if exists "Admin Delete Access" on storage.objects;
drop policy if exists "Admin Insert Access" on storage.objects;
drop policy if exists "Admin Update Access" on storage.objects;

-- Comprobantes: retirar inserciones genéricas (sin carpeta propia, MIME
-- ni tamaño) y la posibilidad de que el cliente edite o borre su comprobante.
drop policy if exists "Auth Insert Receipts" on storage.objects;
drop policy if exists "Users can upload receipts" on storage.objects;
drop policy if exists "receipts_insert_own" on storage.objects;
drop policy if exists "receipts_delete_own_or_staff" on storage.objects;
drop policy if exists "receipts_update_own_or_staff" on storage.objects;

create policy "receipts_insert_own"
  on storage.objects
  for insert
  to authenticated
  with check (
    bucket_id = 'receipts'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and coalesce(metadata ->> 'mimetype', '') in (
      'image/jpeg', 'image/png', 'image/webp', 'image/gif'
    )
    and case
      when (metadata ->> 'size') ~ '^[0-9]+$'
        then (metadata ->> 'size')::bigint between 1 and 5242880
      else false
    end
  );

-- Límites del bucket como segunda barrera independiente de RLS.
-- Solo afectan cargas nuevas; no eliminan archivos existentes.
update storage.buckets
   set file_size_limit = 5242880,
       allowed_mime_types = array[
         'image/jpeg', 'image/png', 'image/webp', 'image/gif'
       ]
 where id in ('receipts', 'product-images', 'brand-assets');

commit;

-- ---------------------------------------------------------------------------
-- VERIFICACIÓN MANUAL (ejecutar por separado después del COMMIT)
-- ---------------------------------------------------------------------------
-- 1) Estas dos consultas deben devolver anon=false y authenticated=false
--    para create_order y cancel_abandoned_orders:
--
-- select p.proname,
--        has_function_privilege('anon', p.oid, 'EXECUTE') as anon,
--        has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated
-- from pg_proc p
-- join pg_namespace n on n.oid = p.pronamespace
-- where n.nspname = 'public'
--   and p.proname in ('create_order', 'cancel_abandoned_orders');
--
-- 2) No deben quedar políticas INSERT en orders, order_items ni installments:
--
-- select schemaname, tablename, policyname, cmd
-- from pg_policies
-- where schemaname = 'public'
--   and tablename in ('orders', 'order_items', 'installments')
--   and cmd = 'INSERT';
--
-- 3) En receipts solo debe quedar receipts_insert_own como política INSERT,
--    y no debe quedar ninguna política UPDATE/DELETE para el dueño.
