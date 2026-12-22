-- Tiendas Sam's — migración 04: activar checkout y pagos seguros
-- Fecha: 2026-12-21
--
-- EJECUTAR SOLO DESPUÉS DE:
--   1. Aplicar migraciones 01, 02 y 03.
--   2. Cargar el stock real por talla desde el panel actualizado.
--   3. Desplegar el frontend nuevo.
--   4. Completar las pruebas de la rama/proyecto de prueba.
--
-- Antes de esta migración, las RPC nuevas existen pero no pueden ejecutarse
-- desde el navegador. Esta migración las habilita para usuarios autenticados;
-- las propias funciones comprueban identidad, rol y estado activo.

begin;

grant execute on function public.create_order_v2(
  uuid, text, text, text, text, text, text, jsonb, text, jsonb, text, integer, numeric
) to authenticated;

grant execute on function public.submit_order_payment(
  uuid, numeric, text, text, text, text
) to authenticated;

grant execute on function public.review_order_payment(
  uuid, text, text
) to authenticated;

grant execute on function public.staff_update_order(
  uuid, public.order_status
) to authenticated;

grant execute on function public.staff_update_tracking(
  uuid, text
) to authenticated;

-- Mantener el modo mantenimiento hasta verificar el flujo real. El
-- administrador puede desactivarlo desde el panel cuando todo esté listo.
update public.site_config
   set is_maintenance = true,
       maintenance_message = 'Estamos terminando una actualización de seguridad. Volvemos pronto.'
 where id = 1;

commit;
