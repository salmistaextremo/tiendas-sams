-- Tiendas Sam's — migración 02: pedidos, stock por talla y pagos verificables
-- Fecha: 2026-12-21
-- Requiere haber aplicado 20261221_01_contencion_critica.sql.
--
-- IMPORTANTE
-- Esta migración crea las funciones nuevas pero NO las habilita para clientes.
-- El checkout y los abonos siguen pausados hasta desplegar el frontend nuevo,
-- ejecutar las pruebas y aplicar la migración que concede EXECUTE.
--
-- Decisiones de negocio aplicadas:
--   * El stock real se lleva por variante de talla.
--   * El vendedor no acredita pagos; solo admin/super_admin pueden hacerlo.
--   * Un pago pendiente no reduce el saldo; uno rechazado tampoco.
--   * Una gift card puede usarse parcialmente y conserva el saldo restante.
--   * Los pedidos cancelados no se reactivan.

begin;

-- ===========================================================================
-- 1. Variantes de producto por talla
-- ===========================================================================
-- El stock actual es global y no permite deducir cuántas unidades hay por
-- talla. Las variantes existentes nacen con stock 0. El administrador cargará
-- las cantidades reales desde el panel antes de habilitar las ventas.

create table if not exists public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  size text not null,
  stock integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint product_variants_stock_check check (stock >= 0),
  constraint product_variants_size_check check (length(btrim(size)) between 1 and 50),
  constraint product_variants_product_size_key unique (product_id, size)
);

insert into public.product_variants (product_id, size, stock, is_active)
select p.id, s.size, 0, coalesce(p.is_active, true)
from public.products p
cross join lateral (
  select distinct btrim(x) as size
  from unnest(coalesce(p.sizes, array[]::text[])) as x
  where nullif(btrim(x), '') is not null
) s
where not exists (
  select 1 from public.product_variants pv
  where pv.product_id = p.id and pv.size = s.size
);

-- Productos sin tallas declaradas usan una variante única.
insert into public.product_variants (product_id, size, stock, is_active)
select p.id, 'Única', 0, coalesce(p.is_active, true)
from public.products p
where not exists (
  select 1 from public.product_variants pv where pv.product_id = p.id
);

alter table public.product_variants enable row level security;

drop policy if exists "product_variants_select_public" on public.product_variants;
create policy "product_variants_select_public"
  on public.product_variants
  for select
  to anon, authenticated
  using (
    is_active = true
    and exists (
      select 1 from public.products p
      where p.id = product_id and p.is_active = true
    )
  );

-- Las políticas de administración se consolidan al recibir las funciones
-- auxiliares de rol. Mientras tanto, solo las RPC SECURITY DEFINER escriben.

alter table public.order_items
  add column if not exists variant_id uuid
  references public.product_variants(id) on delete set null;

create index if not exists idx_order_items_variant_id
  on public.order_items(variant_id);

-- ===========================================================================
-- 2. Gift cards con saldo a favor
-- ===========================================================================

alter table public.gift_cards
  add column if not exists remaining_amount numeric;

update public.gift_cards
   set remaining_amount = case
     when is_used = true then 0
     else coalesce(amount, 0)
   end
 where remaining_amount is null;

alter table public.gift_cards alter column remaining_amount set default 0;
alter table public.gift_cards alter column remaining_amount set not null;

do $migration$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'gift_cards_remaining_amount_check'
      and conrelid = 'public.gift_cards'::regclass
  ) then
    alter table public.gift_cards
      add constraint gift_cards_remaining_amount_check
      check (
        remaining_amount >= 0
        and (amount is null or remaining_amount <= amount)
      );
  end if;
end
$migration$;

create table if not exists public.gift_card_redemptions (
  id uuid primary key default gen_random_uuid(),
  gift_card_id uuid not null references public.gift_cards(id) on delete restrict,
  order_id uuid not null references public.orders(id) on delete restrict,
  amount_usdt numeric not null,
  created_at timestamptz not null default now(),
  reversed_at timestamptz,
  constraint gift_card_redemptions_amount_check check (amount_usdt > 0),
  constraint gift_card_redemptions_card_order_key unique (gift_card_id, order_id)
);

create index if not exists idx_gift_card_redemptions_order
  on public.gift_card_redemptions(order_id);

alter table public.gift_card_redemptions enable row level security;
-- Sin políticas para anon/authenticated: solo las RPC y triggers del sistema
-- pueden leer o escribir esta tabla.

-- ===========================================================================
-- 3. Trazabilidad de pagos y estado del pedido
-- ===========================================================================

alter table public.installments alter column status set default 'pendiente';
alter table public.installments
  add column if not exists reviewed_by uuid references auth.users(id) on delete set null;
alter table public.installments
  add column if not exists reviewed_at timestamptz;
alter table public.installments
  add column if not exists rejection_reason text;

create index if not exists idx_installments_order_status
  on public.installments(order_id, status);

alter table public.orders
  add column if not exists client_request_id uuid;

create unique index if not exists orders_user_client_request_uidx
  on public.orders(user_id, client_request_id)
  where client_request_id is not null;

-- ===========================================================================
-- 4. Retirar triggers antiguos que permitían saltarse las reglas
-- ===========================================================================
-- El stock y los precios de los ítems se gestionan ahora únicamente dentro
-- de create_order_v2(). Los triggers anteriores podían descontar stock sin
-- comprobar existencias o recalcular totales perdiendo descuentos y envío.

drop trigger if exists on_order_item_created on public.order_items;
drop trigger if exists trg_recalculate_order_totals on public.order_items;
drop trigger if exists trg_set_real_item_prices on public.order_items;
drop trigger if exists trg_force_installment_pending on public.installments;
drop trigger if exists trg_revoke_gift_card_on_cancel on public.orders;

drop function if exists public.decrease_stock_on_order();
drop function if exists public.recalculate_order_totals();
drop function if exists public.set_real_item_prices();
drop function if exists public.force_installment_pending();
drop function if exists public.revoke_gift_card_on_cancel();

-- ===========================================================================
-- 5. Entrega de gift cards de fidelidad
-- ===========================================================================
-- El alta explícita del saldo evita que una tarjeta nueva nazca con 0.

create or replace function public.fn_grant_gift_card()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_net_cash numeric;
begin
  if NEW.payment_plan <> 'contado' then return NEW; end if;
  if NEW.status <> 'verificado' then return NEW; end if;

  v_net_cash := NEW.total_usdt - coalesce(NEW.shipping_cost_usdt, 0);
  if v_net_cash < 250 then return NEW; end if;

  if exists (
    select 1 from public.gift_cards where order_id_earned = NEW.id
  ) then
    return NEW;
  end if;

  insert into public.gift_cards (
    user_id, amount, order_id_earned, is_used, is_seen, remaining_amount
  ) values (
    NEW.user_id, 25.00, NEW.id, false, false, 25.00
  );
  return NEW;
end;
$function$;

-- ===========================================================================
-- 6. Cancelación: stock, gift cards y cupón en una sola transición
-- ===========================================================================
-- Se conserva el nombre del trigger existente on_order_cancelled, que llama
-- a esta función. La devolución ocurre una sola vez, al pasar a cancelado.

create or replace function public.restore_stock_on_cancel()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if NEW.status = 'cancelado' and OLD.status <> 'cancelado' then
    -- Pedidos nuevos: reponer la variante exacta.
    update public.product_variants pv
       set stock = pv.stock + oi.quantity,
           updated_at = now()
      from public.order_items oi
     where oi.order_id = NEW.id
       and oi.variant_id = pv.id;

    -- Pedidos históricos anteriores a las variantes: reponer stock legado.
    update public.products p
       set stock = p.stock + oi.quantity
      from public.order_items oi
     where oi.order_id = NEW.id
       and oi.variant_id is null
       and oi.product_id = p.id;

    -- Devolver el importe usado de cada gift card como saldo a favor.
    update public.gift_cards g
       set remaining_amount = least(
             coalesce(g.amount, 0),
             g.remaining_amount + r.amount_usdt
           ),
           is_used = false,
           used_at = null
      from public.gift_card_redemptions r
     where r.order_id = NEW.id
       and r.gift_card_id = g.id
       and r.reversed_at is null;

    update public.gift_card_redemptions
       set reversed_at = now()
     where order_id = NEW.id
       and reversed_at is null;

    -- Liberar el uso del cupón.
    if NEW.coupon_code is not null then
      update public.coupons
         set current_uses = greatest(0, coalesce(current_uses, 0) - 1)
       where code = NEW.coupon_code;
    end if;

    -- Revocar el saldo remanente de gift cards ganadas por este pedido.
    update public.gift_cards
       set remaining_amount = 0,
           is_used = true,
           used_at = coalesce(used_at, now())
     where order_id_earned = NEW.id;

  elsif OLD.status = 'cancelado' and NEW.status <> 'cancelado' then
    raise exception 'Un pedido cancelado no puede reactivarse';
  end if;

  return NEW;
end;
$function$;

-- La limpieza automática anterior cancelaba pedidos con pagos pendientes de
-- revisión. Queda desactivada hasta definir una política de vencimiento segura.
create or replace function public.cancel_abandoned_orders()
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  return;
end;
$function$;

revoke execute on function public.cancel_abandoned_orders()
  from public, anon, authenticated;

-- ===========================================================================
-- 7. Creación de pedido autoritativa
-- ===========================================================================

create or replace function public.create_order_v2(
  p_request_id uuid,
  p_customer_name text,
  p_customer_phone text,
  p_customer_address text,
  p_payment_plan text,
  p_payment_method text,
  p_receipt_url text,
  p_items jsonb,
  p_coupon_code text default null,
  p_gift_card_ids jsonb default '[]'::jsonb,
  p_shipping_state text default null,
  p_initial_installments integer default 1,
  p_initial_payment_usdt numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_user_email text := auth.email();
  v_order_id uuid;
  v_existing record;
  v_raw record;
  v_req record;
  v_prod record;
  v_email_confirmed timestamptz;
  v_profile_active boolean;
  v_maintenance boolean;
  v_recent_orders integer;
  v_rate numeric;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_discounted numeric := 0;
  v_shipping numeric := 0;
  v_before_gift numeric := 0;
  v_gift_applied numeric := 0;
  v_total numeric := 0;
  v_total_bs numeric := 0;
  v_qty_total integer := 0;
  v_coupon_code text := null;
  v_coupon_id uuid;
  v_coupon_max integer;
  v_coupon_current integer;
  v_coupon_percent integer;
  v_gc_ids uuid[] := array[]::uuid[];
  v_gc_ids_applied uuid[] := array[]::uuid[];
  v_gc_amounts numeric[] := array[]::numeric[];
  v_gc_id uuid;
  v_gc_remaining numeric;
  v_gc_is_used boolean;
  v_gc_take numeric;
  v_gc_locked integer := 0;
  v_gc_count integer := 0;
  v_installments integer := 1;
  v_initial_due numeric := 0;
  v_initial_label text := null;
  v_cuota_1 numeric;
  v_cuota_2 numeric;
  v_cuota_3 numeric;
  v_min_apartado numeric;
  v_plan_details jsonb;
  v_initial_status public.order_status;
  v_idx integer;
begin
  -- Identidad y datos básicos.
  if v_user_id is null then
    raise exception 'No autenticado';
  end if;
  if p_request_id is null then
    raise exception 'Falta el identificador de la solicitud';
  end if;

  -- Reintento idempotente de una solicitud ya confirmada.
  select id, total_usdt, total_bs, status
    into v_existing
    from public.orders
   where user_id = v_user_id
     and client_request_id = p_request_id;
  if found then
    return jsonb_build_object(
      'order_id', v_existing.id,
      'total_usdt', v_existing.total_usdt,
      'total_bs', v_existing.total_bs,
      'status', v_existing.status,
      'reused', true
    );
  end if;

  if coalesce(length(btrim(p_customer_name)), 0) < 3
     or length(btrim(p_customer_name)) > 50 then
    raise exception 'El nombre debe tener entre 3 y 50 caracteres';
  end if;
  if length(regexp_replace(coalesce(p_customer_phone, ''), '\D', '', 'g')) < 10 then
    raise exception 'El teléfono debe tener al menos 10 dígitos';
  end if;
  if coalesce(length(btrim(p_customer_address)), 0) < 5
     or length(btrim(p_customer_address)) > 150 then
    raise exception 'La dirección debe tener entre 5 y 150 caracteres';
  end if;
  if p_payment_plan is null
     or p_payment_plan not in ('contado', 'credito', 'apartado') then
    raise exception 'Modalidad de pago inválida';
  end if;
  if p_payment_method is null
     or p_payment_method not in ('bs_pago_movil', 'bs_transfer', 'usdt_binance') then
    raise exception 'Método de pago inválido';
  end if;

  -- Cuenta activa, correo confirmado y tienda habilitada.
  select p.is_active into v_profile_active
    from public.profiles p
   where p.id = v_user_id;
  if v_profile_active is distinct from true then
    raise exception 'La cuenta está inactiva';
  end if;

  select u.email_confirmed_at into v_email_confirmed
    from auth.users u
   where u.id = v_user_id;
  if v_email_confirmed is null then
    raise exception 'Debes confirmar tu correo electrónico antes de comprar';
  end if;

  select coalesce(c.is_maintenance, false)
    into v_maintenance
    from public.site_config c
   where c.id = 1;
  if v_maintenance then
    raise exception 'La tienda está en mantenimiento';
  end if;

  select count(*) into v_recent_orders
    from public.orders o
   where o.user_id = v_user_id
     and o.created_at > now() - interval '5 minutes'
     and o.status <> 'cancelado';
  if v_recent_orders >= 3 then
    raise exception 'Has realizado demasiados pedidos en poco tiempo. Espera 5 minutos.';
  end if;

  -- Tasa BCV autoritativa del servidor.
  select c.bcv_rate into v_rate
    from public.site_config c
   where c.id = 1;
  if v_rate is null or v_rate <= 0 then
    raise exception 'Tasa BCV no configurada. Contacta al administrador.';
  end if;

  -- Validar el arreglo de ítems antes de agregar cantidades.
  if p_items is null
     or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'El pedido no tiene productos';
  end if;
  if jsonb_array_length(p_items) > 50 then
    raise exception 'Demasiadas líneas en el pedido';
  end if;

  for v_raw in
    select *
    from jsonb_to_recordset(p_items)
      as x(variant_id uuid, quantity integer, custom_note text)
  loop
    if v_raw.variant_id is null
       or v_raw.quantity is null
       or v_raw.quantity <= 0 then
      raise exception 'Producto o cantidad inválida';
    end if;
    if length(coalesce(v_raw.custom_note, '')) > 150 then
      raise exception 'La nota de un producto supera 150 caracteres';
    end if;
    v_qty_total := v_qty_total + v_raw.quantity;
  end loop;

  if v_qty_total > 1000 then
    raise exception 'Demasiadas unidades en un solo pedido';
  end if;

  -- Cupón: se bloquea y se recalcula el descuento en servidor.
  if nullif(btrim(coalesce(p_coupon_code, '')), '') is not null then
    v_coupon_code := upper(btrim(p_coupon_code));
    select c.id, c.max_uses, c.current_uses, c.discount_percent
      into v_coupon_id, v_coupon_max, v_coupon_current, v_coupon_percent
      from public.coupons c
     where c.code = v_coupon_code
       and c.is_active = true
     for update;
    if not found then
      raise exception 'Cupón inválido';
    end if;
    if v_coupon_max is not null
       and coalesce(v_coupon_current, 0) >= v_coupon_max then
      raise exception 'Este cupón ya alcanzó su límite de usos';
    end if;
  end if;

  -- Bloquear y validar cada variante una sola vez, agregando cantidades.
  for v_req in
    select
      x.variant_id,
      sum(x.quantity)::integer as total_qty
    from jsonb_to_recordset(p_items)
      as x(variant_id uuid, quantity integer, custom_note text)
    group by x.variant_id
    order by x.variant_id
  loop
    select
      pv.id,
      pv.stock,
      pv.is_active as variant_active,
      pv.size,
      p.id as product_id,
      p.name,
      p.price_usdt,
      p.is_active as product_active
    into v_prod
    from public.product_variants pv
    join public.products p on p.id = pv.product_id
    where pv.id = v_req.variant_id
    for update;

    if not found then
      raise exception 'Producto no encontrado';
    end if;
    if coalesce(v_prod.product_active, false) = false
       or coalesce(v_prod.variant_active, false) = false then
      raise exception 'Producto o talla no disponible: %', v_prod.name;
    end if;
    if v_prod.stock < v_req.total_qty then
      raise exception 'Stock insuficiente para "%" talla %, disponibles %',
        v_prod.name, v_prod.size, v_prod.stock;
    end if;

    v_subtotal := round(v_subtotal + (v_prod.price_usdt * v_req.total_qty), 2);
  end loop;

  if v_coupon_code is not null then
    v_discount := round(v_subtotal * v_coupon_percent::numeric / 100.0, 2);
  end if;
  v_discounted := v_subtotal - v_discount;

  -- Envío: se conserva la regla actual del umbral sobre el subtotal antes
  -- de descuentos. Solo se aceptan tarifas activas.
  if v_subtotal < 50 then
    if nullif(btrim(coalesce(p_shipping_state, '')), '') is null then
      raise exception 'Debes seleccionar un estado de envío';
    end if;
    select s.cost_usdt into v_shipping
      from public.shipping_rates s
     where s.state_name = btrim(p_shipping_state)
       and s.is_active = true;
    if not found then
      raise exception 'Estado de envío no válido';
    end if;
  else
    v_shipping := 0;
  end if;

  v_before_gift := round(v_discounted + v_shipping, 2);

  -- Gift cards: solo contado, sin duplicados, con bloqueo y saldo parcial.
  if p_gift_card_ids is null then
    p_gift_card_ids := '[]'::jsonb;
  end if;
  if jsonb_typeof(p_gift_card_ids) <> 'array' then
    raise exception 'Formato de gift cards inválido';
  end if;
  v_gc_count := jsonb_array_length(p_gift_card_ids);

  if v_gc_count > 0 then
    if p_payment_plan <> 'contado' then
      raise exception 'Las gift cards solo se pueden usar en compras de contado';
    end if;
    if v_gc_count > 20 then
      raise exception 'Demasiadas gift cards en un pedido';
    end if;
    if v_gc_count <> (
      select count(distinct value)
      from jsonb_array_elements_text(p_gift_card_ids)
    ) then
      raise exception 'No se puede aplicar la misma gift card más de una vez';
    end if;

    select array_agg(g.value::uuid order by g.ord)
      into v_gc_ids
      from jsonb_array_elements_text(p_gift_card_ids)
        with ordinality as g(value, ord);

    for v_gc_id in
      select gc.id
        from public.gift_cards gc
       where gc.user_id = v_user_id
         and gc.id = any(v_gc_ids)
       order by gc.id
       for update
    loop
      v_gc_locked := v_gc_locked + 1;
    end loop;

    if v_gc_locked <> v_gc_count then
      raise exception 'Gift Card no válida o no pertenece a tu cuenta';
    end if;

    foreach v_gc_id in array v_gc_ids loop
      select gc.remaining_amount, gc.is_used
        into v_gc_remaining, v_gc_is_used
        from public.gift_cards gc
       where gc.id = v_gc_id;
      if coalesce(v_gc_is_used, true)
         or coalesce(v_gc_remaining, 0) <= 0 then
        raise exception 'Gift Card agotada o no disponible';
      end if;
    end loop;

    foreach v_gc_id in array v_gc_ids loop
      exit when v_gift_applied >= v_before_gift;
      select gc.remaining_amount into v_gc_remaining
        from public.gift_cards gc
       where gc.id = v_gc_id;
      v_gc_take := round(
        least(v_gc_remaining, v_before_gift - v_gift_applied), 2
      );
      if v_gc_take > 0 then
        v_gc_ids_applied := array_append(v_gc_ids_applied, v_gc_id);
        v_gc_amounts := array_append(v_gc_amounts, v_gc_take);
        v_gift_applied := round(v_gift_applied + v_gc_take, 2);
      end if;
    end loop;
  end if;

  v_total := round(greatest(0, v_before_gift - v_gift_applied), 2);
  v_total_bs := round(v_total * v_rate, 2);

  -- Plan de pago calculado por el servidor. No se aceptan banderas de pago
  -- ni montos de cuotas desde el navegador.
  if p_payment_plan = 'contado' then
    v_initial_due := v_total;
    v_initial_label := 'Pago de contado';
    v_plan_details := jsonb_build_object('tipo', 'contado');

  elsif p_payment_plan = 'credito' then
    v_installments := coalesce(p_initial_installments, 1);
    if v_installments < 1 or v_installments > 3 then
      raise exception 'Puedes pagar entre 1 y 3 cuotas al confirmar';
    end if;
    v_cuota_1 := round(v_total / 3.0, 2);
    v_cuota_2 := round(v_total / 3.0, 2);
    v_cuota_3 := round(v_total - v_cuota_1 - v_cuota_2, 2);
    v_initial_due := case v_installments
      when 1 then v_cuota_1
      when 2 then round(v_cuota_1 + v_cuota_2, 2)
      else v_total
    end;
    v_initial_label := case v_installments
      when 1 then 'Cuota 01'
      when 2 then 'Cuotas 01 y 02'
      else 'Cuotas 01 a 03'
    end;
    v_plan_details := jsonb_build_object(
      'tipo', 'credito',
      'cuotas_usdt', jsonb_build_array(v_cuota_1, v_cuota_2, v_cuota_3)
    );

  elsif p_payment_plan = 'apartado' then
    if v_total <= 0 then
      v_initial_due := 0;
    else
      if p_initial_payment_usdt is null then
        raise exception 'Debes indicar el abono inicial';
      end if;
      v_initial_due := round(p_initial_payment_usdt, 2);
      v_min_apartado := round(v_total * 0.30, 2);
      if v_initial_due < v_min_apartado then
        raise exception 'El abono inicial mínimo es 30%% del total';
      end if;
      if v_initial_due > v_total then
        raise exception 'El abono inicial no puede superar el total';
      end if;
    end if;
    v_initial_label := 'Abono inicial';
    v_plan_details := jsonb_build_object(
      'tipo', 'apartado',
      'abono_inicial_usdt', v_initial_due,
      'plazo_dias', 30
    );
  end if;

  if v_initial_due < 0 or v_initial_due > v_total + 0.01 then
    raise exception 'Monto inicial inválido';
  end if;

  -- Comprobante obligatorio si hay algo que pagar en este momento.
  if v_initial_due > 0 then
    if nullif(btrim(coalesce(p_receipt_url, '')), '') is null then
      raise exception 'Debes subir el comprobante de pago';
    end if;
    if left(p_receipt_url, length(v_user_id::text) + 1) <> v_user_id::text || '/' then
      raise exception 'El comprobante no pertenece a tu cuenta';
    end if;
    if not exists (
      select 1
      from storage.objects o
      where o.bucket_id = 'receipts'
        and o.name = p_receipt_url
    ) then
      raise exception 'El comprobante no se encontró en Storage';
    end if;
    v_initial_status := 'pendiente';
  else
    v_initial_status := 'verificado';
  end if;

  -- Inserción idempotente. Antes de este punto no se modificó stock, cupón
  -- ni gift cards; si otra solicitud ganó la carrera, se devuelve la suya.
  insert into public.orders (
    customer_name, customer_phone, customer_address, customer_email, user_id,
    payment_plan, payment_method, total_bs, total_usdt, status, receipt_url,
    payment_plan_details, coupon_code, shipping_cost_usdt, shipping_state,
    bcv_rate_at_order, client_request_id
  ) values (
    btrim(p_customer_name), btrim(p_customer_phone), btrim(p_customer_address),
    v_user_email, v_user_id,
    p_payment_plan::public.payment_plan, p_payment_method,
    v_total_bs, v_total, v_initial_status, p_receipt_url,
    v_plan_details, v_coupon_code, v_shipping,
    case when v_shipping > 0 then btrim(p_shipping_state) else null end,
    v_rate, p_request_id
  )
  on conflict (user_id, client_request_id)
    where client_request_id is not null
    do nothing
  returning id into v_order_id;

  if v_order_id is null then
    select id, total_usdt, total_bs, status
      into v_existing
      from public.orders
     where user_id = v_user_id
       and client_request_id = p_request_id;
    return jsonb_build_object(
      'order_id', v_existing.id,
      'total_usdt', v_existing.total_usdt,
      'total_bs', v_existing.total_bs,
      'status', v_existing.status,
      'reused', true
    );
  end if;

  -- Descontar stock agregado por variante.
  for v_req in
    select
      x.variant_id,
      sum(x.quantity)::integer as total_qty
    from jsonb_to_recordset(p_items)
      as x(variant_id uuid, quantity integer, custom_note text)
    group by x.variant_id
    order by x.variant_id
  loop
    update public.product_variants pv
       set stock = pv.stock - v_req.total_qty,
           updated_at = now()
     where pv.id = v_req.variant_id;
  end loop;

  -- Ítems con precios congelados desde la base.
  insert into public.order_items (
    order_id, product_id, variant_id, product_name, size, quantity, custom_note,
    unit_price_bs, unit_price_usdt, subtotal_bs, subtotal_usdt
  )
  select
    v_order_id,
    p.id,
    pv.id,
    p.name,
    pv.size,
    x.quantity,
    nullif(btrim(coalesce(x.custom_note, '')), ''),
    round(p.price_usdt * v_rate, 2),
    p.price_usdt,
    round(p.price_usdt * x.quantity * v_rate, 2),
    round(p.price_usdt * x.quantity, 2)
  from jsonb_to_recordset(p_items)
    as x(variant_id uuid, quantity integer, custom_note text)
  join public.product_variants pv on pv.id = x.variant_id
  join public.products p on p.id = pv.product_id;

  -- Consumir cupón dentro de la misma transacción.
  if v_coupon_code is not null then
    update public.coupons
       set current_uses = coalesce(current_uses, 0) + 1
     where id = v_coupon_id;
  end if;

  -- Aplicar gift cards, registrar canjes y reflejarlos como pagos verificados
  -- informativos. No se cuentan otra vez contra order.total_usdt porque el
  -- total del pedido ya quedó neto del saldo aplicado.
  if array_length(v_gc_ids_applied, 1) is not null then
    for v_idx in 1..array_length(v_gc_ids_applied, 1) loop
      update public.gift_cards
         set remaining_amount = remaining_amount - v_gc_amounts[v_idx],
             is_used = (remaining_amount - v_gc_amounts[v_idx] <= 0),
             used_at = case
               when remaining_amount - v_gc_amounts[v_idx] <= 0 then now()
               else null
             end,
             order_id_used = v_order_id
       where id = v_gc_ids_applied[v_idx];

      insert into public.gift_card_redemptions (
        gift_card_id, order_id, amount_usdt
      ) values (
        v_gc_ids_applied[v_idx], v_order_id, v_gc_amounts[v_idx]
      );

      insert into public.installments (
        order_id, amount_bs, amount_usdt, method, reference,
        receipt_url, status
      ) values (
        v_order_id,
        round(v_gc_amounts[v_idx] * v_rate, 2),
        v_gc_amounts[v_idx],
        'gift_card',
        'Gift Card ' || upper(left(v_gc_ids_applied[v_idx]::text, 8)),
        null,
        'verificado'
      );
    end loop;
  end if;

  -- Pago inicial pendiente de revisión.
  if v_initial_due > 0 then
    insert into public.installments (
      order_id, amount_bs, amount_usdt, method, reference,
      receipt_url, status
    ) values (
      v_order_id,
      round(v_initial_due * v_rate, 2),
      v_initial_due,
      p_payment_method,
      v_initial_label,
      p_receipt_url,
      'pendiente'
    );
  end if;

  return jsonb_build_object(
    'order_id', v_order_id,
    'total_usdt', v_total,
    'total_bs', v_total_bs,
    'gift_card_applied_usdt', v_gift_applied,
    'status', v_initial_status,
    'reused', false
  );
end;
$function$;

-- ===========================================================================
-- 8. Solicitud y revisión de abonos
-- ===========================================================================

create or replace function public.submit_order_payment(
  p_order_id uuid,
  p_amount numeric,
  p_currency text,
  p_method text,
  p_receipt_url text,
  p_reference text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_order record;
  v_profile_active boolean;
  v_maintenance boolean;
  v_amount_usdt numeric;
  v_amount_bs numeric;
  v_paid numeric := 0;
  v_pending numeric := 0;
  v_available numeric := 0;
  v_pending_count integer := 0;
  v_installment_id uuid;
begin
  if v_user_id is null then raise exception 'No autenticado'; end if;
  if p_order_id is null then raise exception 'Pedido inválido'; end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'Ingresa un monto válido';
  end if;
  if p_method is null
     or p_method not in ('bs_pago_movil', 'bs_transfer', 'usdt_binance') then
    raise exception 'Método de pago inválido';
  end if;
  if p_currency is null or p_currency not in ('bs', 'usdt') then
    raise exception 'Moneda inválida';
  end if;
  if p_method = 'usdt_binance' and p_currency <> 'usdt' then
    raise exception 'Para Binance el monto debe indicarse en USDT';
  end if;
  if p_method in ('bs_pago_movil', 'bs_transfer') and p_currency <> 'bs' then
    raise exception 'Para pago móvil o transferencia el monto debe indicarse en Bs';
  end if;

  select p.is_active into v_profile_active
    from public.profiles p where p.id = v_user_id;
  if v_profile_active is distinct from true then
    raise exception 'La cuenta está inactiva';
  end if;

  select coalesce(c.is_maintenance, false) into v_maintenance
    from public.site_config c where c.id = 1;
  if v_maintenance then
    raise exception 'La tienda está en mantenimiento';
  end if;

  select o.id, o.user_id, o.payment_plan, o.status, o.total_usdt, o.bcv_rate_at_order
    into v_order
    from public.orders o
   where o.id = p_order_id
     and o.user_id = v_user_id
   for update;
  if not found then raise exception 'Pedido no encontrado'; end if;
  if v_order.payment_plan not in ('credito', 'apartado') then
    raise exception 'Este pedido no admite abonos adicionales';
  end if;
  if v_order.status not in ('pendiente', 'verificado') then
    raise exception 'El pedido ya no admite pagos';
  end if;
  if v_order.bcv_rate_at_order is null or v_order.bcv_rate_at_order <= 0 then
    raise exception 'El pedido no tiene tasa BCV válida';
  end if;

  if nullif(btrim(coalesce(p_receipt_url, '')), '') is null then
    raise exception 'Debes subir el comprobante de pago';
  end if;
  if left(p_receipt_url, length(v_user_id::text) + 1) <> v_user_id::text || '/' then
    raise exception 'El comprobante no pertenece a tu cuenta';
  end if;
  if not exists (
    select 1 from storage.objects o
    where o.bucket_id = 'receipts' and o.name = p_receipt_url
  ) then
    raise exception 'El comprobante no se encontró en Storage';
  end if;

  if p_currency = 'usdt' then
    v_amount_usdt := round(p_amount, 2);
    v_amount_bs := round(v_amount_usdt * v_order.bcv_rate_at_order, 2);
  else
    v_amount_bs := round(p_amount, 2);
    v_amount_usdt := round(v_amount_bs / v_order.bcv_rate_at_order, 6);
  end if;
  if v_amount_usdt <= 0 or v_amount_bs <= 0 then
    raise exception 'El monto es demasiado pequeño';
  end if;

  select
    coalesce(sum(i.amount_usdt) filter (
      where i.status = 'verificado' and i.method <> 'gift_card'
    ), 0),
    coalesce(sum(i.amount_usdt) filter (where i.status = 'pendiente'), 0),
    count(*) filter (where i.status = 'pendiente')
  into v_paid, v_pending, v_pending_count
  from public.installments i
  where i.order_id = v_order.id;

  if v_pending_count >= 5 then
    raise exception 'Ya tienes demasiados pagos pendientes de revisión';
  end if;

  v_available := round(v_order.total_usdt - v_paid - v_pending, 6);
  if v_amount_usdt > v_available + 0.01 then
    raise exception 'El monto supera el saldo disponible del pedido';
  end if;

  insert into public.installments (
    order_id, amount_bs, amount_usdt, method, reference,
    receipt_url, status
  ) values (
    v_order.id,
    v_amount_bs,
    v_amount_usdt,
    p_method,
    nullif(btrim(coalesce(p_reference, '')), ''),
    p_receipt_url,
    'pendiente'
  ) returning id into v_installment_id;

  return jsonb_build_object(
    'installment_id', v_installment_id,
    'status', 'pendiente',
    'amount_usdt', v_amount_usdt,
    'amount_bs', v_amount_bs
  );
end;
$function$;


create or replace function public.review_order_payment(
  p_installment_id uuid,
  p_decision text,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_role public.user_role;
  v_active boolean;
  v_inst record;
  v_order_status public.order_status;
begin
  if v_user_id is null then raise exception 'No autenticado'; end if;

  select p.role, p.is_active into v_role, v_active
    from public.profiles p where p.id = v_user_id;
  if coalesce(v_active, false) = false
     or v_role not in ('admin', 'super_admin') then
    raise exception 'Solo un administrador activo puede revisar pagos';
  end if;
  if p_decision is null or p_decision not in ('verificar', 'rechazar') then
    raise exception 'Decisión inválida';
  end if;

  select i.id, i.order_id, i.status, i.method
    into v_inst
    from public.installments i
   where i.id = p_installment_id
   for update;
  if not found then raise exception 'Pago no encontrado'; end if;
  if v_inst.status <> 'pendiente' then
    raise exception 'El pago ya fue revisado';
  end if;
  if v_inst.method = 'gift_card' then
    raise exception 'Un canje de gift card no se revisa manualmente';
  end if;

  select o.status into v_order_status
    from public.orders o
   where o.id = v_inst.order_id
   for update;
  if not found then raise exception 'Pedido no encontrado'; end if;
  if v_order_status = 'cancelado' then
    raise exception 'No se puede revisar un pago de un pedido cancelado';
  end if;

  if p_decision = 'verificar' then
    update public.installments
       set status = 'verificado',
           reviewed_by = v_user_id,
           reviewed_at = now(),
           rejection_reason = null
     where id = v_inst.id;

    -- La primera verificación deja el pedido listo para preparación. Las
    -- cuotas posteriores no cambian el estado logístico.
    if v_order_status = 'pendiente' then
      update public.orders
         set status = 'verificado'
       where id = v_inst.order_id;
    end if;

    return jsonb_build_object('installment_id', v_inst.id, 'status', 'verificado');
  end if;

  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Debes indicar el motivo del rechazo';
  end if;

  update public.installments
     set status = 'rechazado',
         reviewed_by = v_user_id,
         reviewed_at = now(),
         rejection_reason = btrim(p_reason)
   where id = v_inst.id;

  return jsonb_build_object('installment_id', v_inst.id, 'status', 'rechazado');
end;
$function$;

-- ===========================================================================
-- 8B. Transiciones logísticas y número de guía
-- ===========================================================================
-- El vendedor puede preparar, enviar y entregar pedidos, pero no cancelar,
-- acreditar pagos ni modificar el total. Solo se envía cuando el saldo
-- verificado está completo. El cliente no tiene UPDATE directo sobre orders.

create or replace function public.staff_update_order(
  p_order_id uuid,
  p_status public.order_status
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_role public.user_role;
  v_active boolean;
  v_order record;
  v_paid numeric := 0;
  v_remaining numeric := 0;
begin
  if v_user_id is null then raise exception 'No autenticado'; end if;
  select p.role, p.is_active into v_role, v_active
    from public.profiles p where p.id = v_user_id;
  if coalesce(v_active, false) = false
     or v_role not in ('vendedor', 'admin', 'super_admin') then
    raise exception 'Sin permisos para gestionar pedidos';
  end if;
  if p_order_id is null or p_status is null then
    raise exception 'Pedido o estado inválido';
  end if;

  select o.id, o.status, o.total_usdt
    into v_order
    from public.orders o
   where o.id = p_order_id
   for update;
  if not found then raise exception 'Pedido no encontrado'; end if;
  if v_order.status = p_status then
    return jsonb_build_object('order_id', v_order.id, 'status', v_order.status);
  end if;

  if p_status = 'enviado' then
    if v_order.status in ('pendiente', 'enviado', 'entregado', 'cancelado') then
      raise exception 'El pedido debe tener el pago inicial verificado antes de enviarse';
    end if;
    select coalesce(sum(i.amount_usdt), 0)
      into v_paid
      from public.installments i
     where i.order_id = v_order.id
       and i.status = 'verificado'
       and i.method <> 'gift_card';
    v_remaining := round(v_order.total_usdt - v_paid, 2);
    if v_remaining > 0.01 then
      raise exception 'No se puede enviar: el pedido tiene un saldo pendiente de % USD',
        v_remaining;
    end if;

  elsif p_status = 'entregado' then
    if v_order.status <> 'enviado' then
      raise exception 'Solo se puede marcar entregado un pedido enviado';
    end if;

  elsif p_status = 'cancelado' then
    if v_role not in ('admin', 'super_admin') then
      raise exception 'Solo un administrador puede cancelar pedidos';
    end if;
    if v_order.status not in (
      'pendiente', 'verificado', 'confirmado', 'cuota1_confirmada',
      'cuota2_confirmada', 'cuota3_confirmada', 'registro_pago'
    ) then
      raise exception 'El pedido ya fue enviado, entregado o cancelado';
    end if;

  else
    raise exception 'Transición de estado no permitida';
  end if;

  update public.orders
     set status = p_status
   where id = v_order.id;

  return jsonb_build_object('order_id', v_order.id, 'status', p_status);
end;
$function$;


create or replace function public.staff_update_tracking(
  p_order_id uuid,
  p_tracking_number text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_role public.user_role;
  v_active boolean;
  v_order record;
  v_tracking text;
begin
  if v_user_id is null then raise exception 'No autenticado'; end if;
  select p.role, p.is_active into v_role, v_active
    from public.profiles p where p.id = v_user_id;
  if coalesce(v_active, false) = false
     or v_role not in ('vendedor', 'admin', 'super_admin') then
    raise exception 'Sin permisos para gestionar pedidos';
  end if;
  v_tracking := nullif(btrim(coalesce(p_tracking_number, '')), '');
  if v_tracking is not null and length(v_tracking) > 50 then
    raise exception 'El número de guía supera 50 caracteres';
  end if;

  select o.id, o.status into v_order
    from public.orders o where o.id = p_order_id for update;
  if not found then raise exception 'Pedido no encontrado'; end if;
  if v_order.status = 'cancelado' then
    raise exception 'No se puede editar la guía de un pedido cancelado';
  end if;

  update public.orders
     set tracking_number = v_tracking
   where id = v_order.id;

  return jsonb_build_object('order_id', v_order.id, 'tracking_number', v_tracking);
end;
$function$;

-- ===========================================================================
-- 9. Las funciones nuevas permanecen deshabilitadas para clientes
-- ===========================================================================
-- La migración de activación (después del frontend y las pruebas) concederá:
--   create_order_v2, submit_order_payment -> authenticated
--   review_order_payment -> authenticated (la propia función comprueba admin)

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
