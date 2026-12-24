# Diseño unificado de Tiendas Sam's

## Alcance

El lenguaje visual de la maqueta aprobada se trasladó a las páginas reales:

- Tienda: `index.html`
- Portal del cliente: `portal.html`
- Administrador: `admin.html`
- Información y políticas: `info.html`
- Maqueta de referencia: `prototipo.html`

La hoja compartida es `sams-ui.css` y se carga después de los estilos propios
de cada página. Los flujos reales de autenticación, checkout, permisos,
comprobantes, pedidos, abonos y PWA se conservan.

## Tipografía y tokens

- Una sola familia sans serif: **Inter**, con pesos 400–900.
- Fondo: `#fcfbf8`; superficie: `#ffffff`; tinta: `#111111`.
- Amarillo de marca: `#ffea61`; hover: `#f2d94e`.
- Texto secundario: `#6f6a63`; borde: `#e9e6df`; superficie suave: `#f5f3ec`.
- Radios: 28 px para contenedores principales, 16 px para campos y 999 px para
  botones, pestañas y etiquetas.

## Componentes compartidos

- **Botones primarios:** píldora amarilla, texto negro, peso 800, 48 px de alto
  mínimo y estado hover más oscuro.
- **Campos:** fondo cálido, borde suave, radio 14 px y foco azul accesible o
  halo amarillo en campos de formulario.
- **Modales:** radio 28 px, sombra profunda, cierre circular y fondo con blur.
- **Navegación inferior:** barra completa de 72 px, fondo blanco translúcido,
  borde superior y estado activo en negro/amarillo.
- **Cabecera de tienda:** botón circular negro **USD/Bs** y botón de carrito en
  píldora negra con bolsa amarilla y contador blanco.
- **Portal en modal:** «Mi cuenta», «Pedidos», «Perfil» y los enlaces de cuenta
  abren el portal en una ventana centrada con cabecera propia y cierre por ✕,
  clic fuera o Escape. Dentro se conserva el portal real, con su login y sus
  pedidos. El iframe solo puede incrustarse desde el mismo dominio.
- **Ventana vertical:** el modal del portal mide 440 px de ancho por hasta
  860 px de alto en escritorio (más alto que ancho), de modo que el portal
  interno usa su diseño móvil. En móvil ocupa el ancho disponible y casi toda
  la altura de la pantalla.
- La pantalla de acceso del portal ya no muestra el logo superpuesto sobre la
  imagen; la cabecera del modal conserva el icono y el nombre de Tiendas Sam's.
- **Contador inferior:** el botón «Carrito» de la navegación móvil muestra un
  badge amarillo con la cantidad de unidades cuando hay productos; se oculta en
  cero y se actualiza junto con el contador de la cabecera.
- **Cabeceras:** fondo cálido translúcido y borde inferior en la tienda, portal
  y administrador.
- **Estados:** foco visible azul de 3 px y respeto a `prefers-reduced-motion`.

## Tienda (`index.html`)

- Hero oscuro con imagen real del catálogo, etiqueta en píldora amarilla, CTA en
  píldora y nuevas etiquetas informativas: envío gratis desde $50, pago en Bs o
  USDT y envíos nacionales.
- La cabecera de navegación y el hero son rectangulares, sin bordes redondeados,
  tanto en escritorio como en móvil.
- Categorías ahora son píldoras blancas; la activa se muestra en amarillo.
- Se corrigió el scroll horizontal: en móvil el carrusel de categorías empieza
  en «Todo».
- Tarjetas rediseñadas: borde, radio 20 px, categoría, nombre, precio,
  disponibilidad por talla, botones reales de tallas y CTA «Añadir al carrito».
- Cada tarjeta usa las variantes reales de Supabase y respeta el stock. Desde
  la tarjeta se puede seleccionar la talla y agregar una unidad sin abrir el
  modal.
- Modal de producto alineado con la vista rápida aprobada:
  - imagen centrada con `object-fit: contain` sobre fondo suave;
  - lupa en la esquina inferior derecha;
  - visor de imagen independiente, con cierre mediante botón, clic fuera o Escape;
  - categoría en cápsula amarilla, tipografía Inter, tallas alineadas a la
    izquierda, cantidad y botón principal centrados;
  - se mantienen nota, cantidad, stock real y estados de talla agotada.
- Reseñas existentes conservan su contenido real; solo se armonizó su tarjeta.
- La cabecera y la navegación inferior usan el mismo lenguaje que la maqueta.

### Selector USD/Bs de la cabecera

- Botón circular negro con texto amarillo: muestra **USD** por defecto y
  cambia a **Bs** al pulsarlo; un segundo clic vuelve a USD.
- El cambio es inmediato y actualiza las tarjetas, el precio del modal, el
  carrito y el checkout (importes de cuotas, total, pagar ahora y referencias).
- Usa la tasa BCV cargada al iniciar (`fetchBCVRate`), la misma que se muestra
  como referencia en el carrito. Si la tasa no está disponible, avisa y no
  cambia la moneda.
- La preferencia se guarda en `localStorage` (`sams_display_currency`).
- Si el checkout está abierto, pide cerrarlo antes de cambiar de moneda para no
  perder los campos ya ingresados.

## Portal (`portal.html`)

- Acceso con la fotografía real del hero de la marca y el logo sobre una
  pastilla clara para asegurar contraste.
- Botones de acceso y formularios en el nuevo sistema de píldoras y campos.
- Panel de pedidos: fondo de marca, cabecera fija translúcida, títulos Inter,
  tarjetas de pedido con radio 28 px y sombra suave.
- Se conservan pestañas, comprobantes, abonos, reseñas y perfil.

## Administrador (`admin.html`)

- Fondo de marca y tarjeta de acceso con logo, bordes suaves y sombra.
- Cabecera fija translúcida.
- KPIs con radio 24 px y tipografía Inter; barras de color laterales retiradas
  para priorizar jerarquía de contenido.
- **KPIs en móvil:** «Ventas del Mes» ocupa toda la fila como tarjeta principal;
  «Pedidos por Enviar», «Pagos por Verificar» y «Bajo Inventario» se muestran
  juntas en una sola fila de tres columnas iguales con tipografía y relleno
  compactos.
- Pestañas en una píldora blanca con la activa en amarillo.
- Tablas, filtros, botones y modales con las mismas escalas visuales.
- No se modificó ningún permiso ni dato de gestión.
- **Menú lateral de administración:**
  - Las pestañas horizontales y el botón «Descargar reporte» se ocultaron de la
    cabecera del contenido.
  - Un botón de hamburguesa negro con líneas amarillas abre una barra lateral
    negra (`#111111`) de 320 px con todas las secciones en vertical y texto
    blanco: Pedidos, Abonos, Productos, Categorías, Usuarios, Solicitudes,
    Cupones, Gift Cards, Envíos, Reseñas y Diseño Web.
  - La sección activa se marca con fondo translúcido claro, punto amarillo y
    texto blanco en negrita.
  - «Descargar reporte» queda al pie de la barra lateral y abre el mismo modal
    de exportación existente.
  - Al elegir una sección se muestra su panel central, se actualiza el título y
    se cierra el menú. El menú también se cierra con ✕, clic fuera o Escape.
  - Los elementos `data-admin-only` siguen ocultándose para el rol vendedor:
    solo ve Pedidos, Abonos y Descargar reporte.
- **Tarjetas minimizadas en móvil:** todas las filas de las tablas del
  administrador (pedidos, abonos, productos, categorías, usuarios, solicitudes,
  cupones, gift cards, envíos, reseñas y configuración) se transforman en
  tarjetas compactas que muestran solo el dato principal y un botón
  «Ver detalles». Al pulsarlo se despliegan los demás campos y las acciones de
  esa tarjeta; el botón cambia a «Ocultar». Las demás permanecen cerradas.
  En escritorio se mantienen las tablas completas, sin el control móvil.

## Información (`info.html`)

- Títulos y tarjetas con Inter, radio 28 px, fondo cálido y sombra suave.
- Se mantienen todos los textos de políticas, FAQ y enlaces.

## Validación realizada

Pruebas en Edge headless con emulación móvil real (390 × 844):

| Comprobación | Resultado |
| --- | --- |
| Fuente del cuerpo y títulos | Inter en tienda, portal, admin e información |
| Hoja compartida cargada | Sí en las cuatro páginas y la maqueta |
| Desbordamiento horizontal en index | No (`scrollWidth = 390`) |
| Desbordamiento en portal/admin/info (acceso) | No |
| Productos/variantes reales en tienda | 8 productos, 26 botones de talla |
| Añadir desde tarjeta | Carrito actualizado, contador visible |
| Modal de producto | Imagen `object-fit: contain`, título real |
| Zoom de imagen | Abre visor; Escape cierra solo el visor; segundo Escape cierra el modal |
| Búsqueda con acento | «Pantal» encuentra el producto correcto |
| Selector de moneda | USD → Bs → USD; `$ 15.50` → `Bs 14.708,98` con la tasa real |
| Botones de cabecera | USD circular negro y carrito negro con bolsa amarilla/contador blanco |
| Menú lateral de admin | 11 pestañas + descarga; barra negra/texto blanco; cambio de panel y cierre con Escape |
| Permisos de vendedor | Solo Pedidos, Abonos y Descargar reporte |
| KPIs móviles (486 px) | 3 columnas; primera tarjeta a todo el ancho; las otras tres en la misma fila (145 px cada una) |
| Tarjetas colapsables en móvil | Reseñas y envíos: 78 px cerradas, una abre sus campos y las demás siguen cerradas; en escritorio las columnas siguen visibles |
| Portal como modal | Abre desde la cabecera y la navegación inferior, iframe interno, cierre por fondo/Escape, contador inferior sincronizado |
| Errores de JavaScript en las pruebas | Ninguno |

La validación se hizo contra la estación local con datos reales de Supabase.

## Publicación en producción

- Pull Request #5 fusionado en `main`.
- Commit de fusión: `1bcfd8423721f7ffcdea17d38f19c1c0481e72b8`.
- Vercel marcó como Ready los dos proyectos.
- Verificado en `https://tiendas-sams.vercel.app/`:
  - Tienda con `sams-ui.css`, Inter, selector USD/Bs y botones de cabecera.
  - `admin.html` con menú lateral y decoración de tarjetas colapsables.
  - `portal.html` con Inter y la hoja compartida.
  - `prototipo.html` con imagen ampliable y visor de foto.
  - `sw.js` con `tiendas-sams-v14` y `sams-ui.css` precacheado.
- `is_maintenance=false`: la tienda continúa abierta.

## Pendiente

- Revisar las pantallas autenticadas de portal y admin en la Preview (durante
  la implementación, el PAT disponible devolvió 401 y no se pudo preparar una
  sesión de prueba administrativa).
- Corregir en el catálogo real las imágenes que no corresponden a su producto
  (por ejemplo, Jogger Cargo Beige y Chaqueta Oversize Bomber).
- Validar las imágenes del hero y el contraste en dispositivos reales.
- Hacer pruebas de usabilidad con clientes y medir efectividad, tiempo y
  satisfacción según la guía UX/UI.
