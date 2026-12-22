-- Tiendas Sam's — migración 05: corregir política de subida de comprobantes
-- Fecha: 2026-12-22
--
-- La política receipts_insert_own comparaba metadata->>'mimetype' y
-- metadata->>'size' durante el INSERT de Storage. Esa comparación resultó
-- frágil con la versión actual de Storage: rechazaba comprobantes JPEG
-- válidos de ~35 KB. El bucket receipts ya tiene:
--   * public = false
--   * file_size_limit = 5 MB
--   * allowed_mime_types = jpeg, png, webp, gif
-- Storage API hace cumplir esas restricciones de bucket antes de aceptar la
-- subida. La RLS solo debe garantizar que cada usuario escriba en su carpeta.

begin;

drop policy if exists "receipts_insert_own" on storage.objects;

create policy "receipts_insert_own"
  on storage.objects
  for insert
  to authenticated
  with check (
    bucket_id = 'receipts'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

commit;
