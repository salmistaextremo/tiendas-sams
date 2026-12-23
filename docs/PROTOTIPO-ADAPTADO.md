# Prototipo visual adaptado a Tiendas Sam's

## Qué es

`prototipo.html` es una **maqueta funcional aislada** para evaluar una posible
evolución visual de la tienda. No sustituye al catálogo actual y **no procesa
pedidos**. El catálogo, las variantes, el stock, las categorías, las reseñas y
la configuración del hero se leen en vivo de Supabase con la clave pública,
igual que en la tienda.

URL en Preview: `/prototipo` (limpia por `cleanUrls`).

## Revisión del prototipo original

### Lo aprovechable

- Jerarquía editorial clara y hero de gran formato.
- Tarjetas de producto con selección de talla y acción de compra visibles.
- Filtros por categoría, búsqueda y estados vacíos recuperables.
- Favoritos con interacción real y vista dedicada.
- Cambio de moneda USD/Bs y barra de progreso de envío gratis.
- Navegación inferior con zonas táctiles amplias.

### Lo que no se podía publicar tal cual

| Problema | Riesgo | Tratamiento en la adaptación |
| --- | --- | --- |
| `cdn.tailwindcss.com` en el HTML | CSP actual lo bloquea; Tailwind lo desaconseja para producción | Tailwind v3.4.17 compilado localmente en `prototipo.css` |
| «Compra como invitada» y `completeGuestCheckout()` | Solo mostraba un toast y vaciaba el carrito; no creaba un pedido | Se eliminó la simulación. El carrito enlaza a la tienda real |
| Zelle y WhatsApp como métodos de pago | No son métodos del backend real; los reales son transferencia Banesco, Pago Móvil Banesco y USDT/Binance | Se muestran solo los métodos reales, como información; la compra real sigue en la tienda |
| Productos, precios, fotos y categorías inventados | No representan la tienda | Se consultan productos/variantes/categorías reales de Supabase |
| Reseñas y cifras falsas («1,400 pedidos», «4.9/5», nombres inventados) | Publicidad engañosa y pérdida de confianza | Se usan las reseñas aprobadas reales y se calcula su promedio y cantidad |
| Tasa BCV fija 52,50 | Precios en Bs incorrectos | Se consulta la tasa oficial con respaldo en `site_config.bcv_rate`; el botón informa si no hay tasa |
| Logo «S» genérico, colores #FACC15/#0F0F0F y fuentes Inter/Plus Jakarta | No corresponde a la identidad actual | Se usa el logo real, la paleta de la tienda y una sola familia sans serif: Inter |
| Botón de instalar PWA con `showToast('Instalación iniciada')` | Falso control: no instala nada | Se omitió de la maqueta; la tienda actual conserva la instalación nativa funcional |
| Botón «Probar estado vacío» y vista «Diagnóstico» | Herramientas internas de demo dentro de la tienda | Se retiraron de la maqueta |
| Tallas fijas S/M/L/XL y cantidad sin límite | Ignora variantes y stock reales | Se muestran solo las variantes reales por producto y se bloquean tallas agotadas; el carrito respeta el stock |
| Favoritos solo en memoria | Se pierden al recargar | En la maqueta se guardan en `localStorage` solo para poder probar el flujo; al integrar habría que decidir persistencia real |
| Imagen/nombre clicables con `onclick` en `div`/`h3` | Inaccesible por teclado | Son botones semánticos con etiqueta accesible |
| Tamaños táctiles de 28–36 px | Difíciles de usar en móvil | Botones y acciones principales de al menos 44 px |
| Sin Escape, sin foco inicial ni retorno de foco | Modales difíciles con teclado y lectores de pantalla | Se cierra con Escape, se enfoca el botón de cierre y se devuelve el foco al cerrar |
| Sin foco visible ni `prefers-reduced-motion` | Barrera de accesibilidad | Foco azul visible y reducción de animaciones si la persona lo prefiere |
| `toast` sin región viva | Los lectores de pantalla pueden no anunciar cambios | `role="status"` con `aria-live="polite"` |

## Decisiones de adaptación

- **Tipografía:** una sola familia sans serif, **Inter**, para títulos, texto y
  controles en toda la tienda.
- **Paleta:** `#fcfbf8` fondo, `#ffffff` superficie, `#111111` tinta,
  `#ffea61` amarillo de marca y `#f2d94e` para hover.
- **Hero:** se usan las tres imágenes y textos de `site_config.hero_details`;
  no hay avance automático. El CTA busca la categoría real que corresponde al
  mensaje (pantalones, oversize/abrigos, camisetas, etc.).
- **Precios:** USD por defecto; el botón de moneda usa tasa BCV real. La
  conversión en Bs es una referencia visible, no inventada.
- **Reseñas:** se muestran hasta tres reseñas aprobadas con texto, además del
  promedio y total calculados con los datos aprobados. Los correos se muestran
  como «Cliente».
- **Vista rápida:** la imagen se muestra completa y centrada con
  `object-fit: contain`, sobre fondo cálido, y lleva una lupa en la esquina
  inferior derecha que abre un visor de imagen independiente.
- **Compra:** el prototipo permite armar un carrito y probar variantes, pero no
  finge cobrar ni crear pedidos. El botón final lleva a la tienda actual.
- **Favoritos:** se guardan en el navegador solo para la demo. No se presentan
  como sincronizados con una cuenta.
- **Datos:** si Supabase falla, se muestra un estado de error con botón
  «Reintentar» y enlace a la tienda actual; no hay productos de ejemplo.

## Compilación de estilos

El CSS se generó con Tailwind CLI v3.4.17 y quedó versionado en `prototipo.css`.
No requiere Node en tiempo de ejecución ni CDN de Tailwind.

```text
tailwindcss.exe -c prototipo-tailwind.config.cjs -i prototipo-tailwind.input.css -o prototipo.css --minify
```

`prototipo-tailwind.config.cjs` define los colores y fuentes de la marca;
`prototipo-tailwind.input.css` contiene las directivas de Tailwind y los pocos
estilos propios (animaciones, `.touch-target`, foco y movimiento reducido).

## Pendiente antes de integrarlo a la tienda real

1. Aprobar la dirección visual en la Preview.
2. Decidir si se incorpora el patrón de talla + agregar en la tarjeta o se
   conserva la ficha actual como única entrada.
3. Definir el futuro de Favoritos (servidor o navegador) antes de prometer
   sincronización.
4. Medir con pruebas de usabilidad: éxito al encontrar una prenda, comprensión
   del stock, tiempo para agregar al carrito y comprensión de precios en Bs.
5. Si se quisiera compra de invitado, Zelle u otra función nueva, diseñar
   primero el flujo real, la seguridad, la base de datos y la operación de pagos.
