-- Tiendas Sam's — migración 03: roles, RLS, Storage y privilegios
-- Fecha: 2026-12-21
-- Requiere migraciones 01 y 02 aplicadas.
--
-- Esta migración NO reactiva las ventas. Las RPC de pedidos y pagos siguen
-- sin EXECUTE para clientes hasta ejecutar 20261221_04_activar_rpc.sql después
-- de desplegar el frontend y completar las pruebas.
--
-- Se crean funciones nuevas en app_private para no depender ni modificar las
-- funciones históricas del esquema private que usan los triggers de rol.

begin;

-- ===========================================================================
-- 1. Funciones auxiliares de autorización
-- ===========================================================================

create schema if not exists app_private;
grant usage on schema app_private to anon, authenticated;

create or replace function app_private.is_active_user()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.is_active is true
  );
$function$;

create or replace function app_private.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.is_active is true
      and p.role in ('admin', 'super_admin')
  );
$function$;

create or replace function app_private.is_super_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.is_active is true
      and p.role = 'super_admin'
  );
$function$;

create or replace function app_private.is_seller_area()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.is_active is true
      and p.role in ('vendedor', 'admin', 'super_admin')
  );
$function$;

revoke all on all functions in schema app_private from public;
grant execute on all functions in schema app_private to anon, authenticated;

-- Las funciones históricas de private ya no son necesarias para las políticas.
-- Los triggers SECURITY DEFINER que las invocan siguen funcionando con su owner.
-- Se retira EXECUTE directo a los roles web para reducir la superficie RPC.
revoke all on all functions in schema private from public, anon, authenticated;

-- ===========================================================================
-- 2. Perfil propio mediante RPC (sin permiso de UPDATE directo)
-- ===========================================================================
-- Se elimina la versión de dos argumentos para no dejar una puerta antigua.
-- El portal actualizado llama a update_own_profile(text, text, text).

drop function if exists public.update_own_profile(text, text);

create or replace function public.update_own_profile(
  p_full_name text,
  p_phone text,
  p_address text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then raise exception 'No autenticado'; end if;
  if coalesce(length(btrim(p_full_name)), 0) not between 3 and 50 then
    raise exception 'El nombre debe tener entre 3 y 50 caracteres';
  end if;
  if length(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')) < 10 then
    raise exception 'El teléfono debe tener al menos 10 dígitos';
  end if;
  if coalesce(length(btrim(p_address)), 0) not between 5 and 150 then
    raise exception 'La dirección debe tener entre 5 y 150 caracteres';
  end if;

  update public.profiles
     set full_name = btrim(p_full_name),
         phone = btrim(p_phone),
         address = btrim(p_address)
   where id = auth.uid()
     and is_active is true;

  if not found then
    raise exception 'La cuenta está inactiva o no existe';
  end if;
end;
$function$;

-- ===========================================================================
-- 3. Retirar todas las políticas anteriores y consolidarlas
-- ===========================================================================

do $cleanup$
declare
  r record;
begin
  for r in
    select schemaname, tablename, policyname
    from pg_policies
    where (
      schemaname = 'public'
      and tablename = any (array[
        'categories', 'coupons', 'gift_cards', 'installments', 'order_items',
        'orders', 'products', 'product_variants', 'profiles', 'reviews',
        'role_change_audit', 'shipping_rates', 'site_config', 'upgrade_requests'
      ])
    )
    or (
      schemaname = 'storage'
      and tablename = 'objects'
    )
  loop
    execute format(
      'drop policy %I on %I.%I',
      r.policyname, r.schemaname, r.tablename
    );
  end loop;
end;
$cleanup$;

-- Catálogo y configuración pública.

create policy "categories_select_public"
  on public.categories for select to anon, authenticated
  using (true);

create policy "categories_admin_all"
  on public.categories for all to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "products_select_public_or_admin"
  on public.products for select to anon, authenticated
  using (coalesce(is_active, false) = true or app_private.is_admin());

create policy "products_admin_all"
  on public.products for all to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "product_variants_select_public_or_admin"
  on public.product_variants for select to anon, authenticated
  using (
    (
      is_active = true
      and exists (
        select 1 from public.products p
        where p.id = product_id and p.is_active = true
      )
    )
    or app_private.is_admin()
  );

create policy "product_variants_admin_all"
  on public.product_variants for all to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "shipping_rates_select_active_or_admin"
  on public.shipping_rates for select to anon, authenticated
  using (is_active = true or app_private.is_admin());

create policy "shipping_rates_admin_all"
  on public.shipping_rates for all to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "site_config_select_public"
  on public.site_config for select to anon, authenticated
  using (true);

create policy "site_config_admin_all"
  on public.site_config for all to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "coupons_admin_all"
  on public.coupons for all to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

-- Perfiles.

create policy "profiles_select_own_or_admin"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()) or app_private.is_admin());

create policy "profiles_update_admin_only"
  on public.profiles for update to authenticated
  using (
    app_private.is_admin()
    and (
      role <> 'super_admin'::public.user_role
      or app_private.is_super_admin()
    )
  )
  with check (
    app_private.is_admin()
    and (
      role <> 'super_admin'::public.user_role
      or app_private.is_super_admin()
    )
  );

create policy "profiles_delete_super_admin"
  on public.profiles for delete to authenticated
  using (app_private.is_super_admin());

-- Pedidos: solo lectura directa. Las escrituras pasan por RPC.

create policy "orders_select_own_or_seller_area"
  on public.orders for select to authenticated
  using (
    user_id = (select auth.uid())
    or customer_email = auth.email()
    or app_private.is_seller_area()
  );

create policy "order_items_select_accessible_order"
  on public.order_items for select to authenticated
  using (
    exists (
      select 1 from public.orders o where o.id = order_items.order_id
    )
  );

create policy "installments_select_accessible_order"
  on public.installments for select to authenticated
  using (
    exists (
      select 1 from public.orders o where o.id = installments.order_id
    )
  );

-- Gift cards y reseñas.

create policy "gift_cards_select_own_or_admin"
  on public.gift_cards for select to authenticated
  using (user_id = (select auth.uid()) or app_private.is_admin());

create policy "gift_cards_update_admin"
  on public.gift_cards for update to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "reviews_select_approved_own_or_admin"
  on public.reviews for select to anon, authenticated
  using (
    is_approved is true
    or user_id = (select auth.uid())
    or app_private.is_admin()
  );

create policy "reviews_insert_own_pending_after_delivery"
  on public.reviews for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and is_approved is false
    and exists (
      select 1 from public.orders o
      where o.user_id = (select auth.uid())
        and o.status in ('enviado', 'entregado')
    )
  );

create policy "reviews_admin_update_delete"
  on public.reviews for update to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "reviews_admin_delete"
  on public.reviews for delete to authenticated
  using (app_private.is_admin());

-- Solicitudes de vendedor.

create policy "upgrade_requests_select_own_or_admin"
  on public.upgrade_requests for select to authenticated
  using (user_id = (select auth.uid()) or app_private.is_admin());

create policy "upgrade_requests_insert_own_pending"
  on public.upgrade_requests for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and status = 'pendiente'
  );

create policy "upgrade_requests_admin_update"
  on public.upgrade_requests for update to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

create policy "upgrade_requests_admin_delete"
  on public.upgrade_requests for delete to authenticated
  using (app_private.is_admin());

-- Auditoría de roles: solo lectura del superadministrador.

create policy "role_change_audit_select_super_admin"
  on public.role_change_audit for select to authenticated
  using (app_private.is_super_admin());

-- ===========================================================================
-- 4. Storage
-- ===========================================================================

create policy "product_images_select_public"
  on storage.objects for select to anon, authenticated
  using (bucket_id = 'product-images');

create policy "product_images_admin_all"
  on storage.objects for all to authenticated
  using (bucket_id = 'product-images' and app_private.is_admin())
  with check (bucket_id = 'product-images' and app_private.is_admin());

create policy "brand_assets_select_public"
  on storage.objects for select to anon, authenticated
  using (bucket_id = 'brand-assets');

create policy "brand_assets_admin_all"
  on storage.objects for all to authenticated
  using (bucket_id = 'brand-assets' and app_private.is_admin())
  with check (bucket_id = 'brand-assets' and app_private.is_admin());

create policy "receipts_insert_own"
  on storage.objects for insert to authenticated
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

create policy "receipts_select_own_or_seller_area"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'receipts'
    and (
      (storage.foldername(name))[1] = (select auth.uid())::text
      or app_private.is_seller_area()
    )
  );

-- No se crean políticas de UPDATE ni DELETE para receipts: los comprobantes
-- presentados no pueden ser reemplazados ni borrados por el cliente.

-- ===========================================================================
-- 5. Privilegios de tablas: mínimo necesario
-- ===========================================================================

revoke all on all tables in schema public from public, anon, authenticated;

-- Lectura sujeta a RLS para catálogo y datos propios.
grant select on all tables in schema public to anon, authenticated;

-- Escrituras administrativas directas que usa el panel.
grant insert, update, delete on public.categories to authenticated;
grant insert, update, delete on public.products to authenticated;
grant insert, update, delete on public.product_variants to authenticated;
grant insert, update, delete on public.coupons to authenticated;
grant insert, update on public.site_config to authenticated;
grant insert, update, delete on public.shipping_rates to authenticated;
grant insert, update, delete on public.reviews to authenticated;
grant insert, update, delete on public.upgrade_requests to authenticated;
grant update, delete on public.profiles to authenticated;
grant update on public.gift_cards to authenticated;

-- orders, order_items e installments quedan solo con SELECT directo.
-- Las altas y cambios se hacen mediante funciones SECURITY DEFINER.
-- gift_card_redemptions y role_change_audit no reciben escritura directa.

-- ===========================================================================
-- 6. Funciones: EXECUTE mínimo
-- ===========================================================================

revoke all on all functions in schema public from public, anon, authenticated;

-- RPC de perfil y operaciones propias que siguen disponibles antes de activar
-- el nuevo checkout.
grant execute on function public.update_own_profile(text, text, text) to authenticated;
grant execute on function public.mark_gift_card_seen() to authenticated;
grant execute on function public.request_account_deletion() to authenticated;
grant execute on function public.validate_coupon(text) to authenticated;

-- Si se reejecuta esta migración, las funciones de pedidos y pagos siguen
-- expresamente revocadas hasta la migración 04.
revoke all on function public.create_order_v2(
  uuid, text, text, text, text, text, text, jsonb, text, jsonb, text, integer, numeric
) from public, anon, authenticated;
revoke all on function public.submit_order_payment(
  uuid, numeric, text, text, text, text
) from public, anon, authenticated;
revoke all on function public.review_order_payment(
  uuid, text, text
) from public, anon, authenticated;
revoke all on function public.staff_update_order(
  uuid, public.order_status
) from public, anon, authenticated;
revoke all on function public.staff_update_tracking(
  uuid, text
) from public, anon, authenticated;

commit;
