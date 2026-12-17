# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

**Quanto** is a progressive web app (PWA) that works as a personal savings guide for grocery shopping: it compares product prices per 100g/ml, keeps shopping lists with a budget, remembers every price you see or pay (per product and store) and turns that memory into price traffic lights, store comparisons, restock suggestions and concrete savings tips. The entire app runs locally in the browser—no backend required until API integration is needed.

- **Live**: https://franciscombp.github.io/compras/
- **Architecture**: HTML + vanilla JavaScript + localStorage (no build, no dependencies)
- **iPhone app**: native SwiftUI in `ios/` that runs the same logic (`ocr.js`, `store.js`, `ahorro.js`) through JavaScriptCore; see "iOS app" below
- **Design system**: Red color scheme (#c41e1e) inspired by Supermaxi/Comisariato supermarkets
- **Offline**: Service Worker with network-first caching strategy

## Development

All commands run from the repository root. The root `package.json` only holds shortcuts; it has no dependencies.

### Run locally (web)

```bash
npm run serve          # = python3 -m http.server 8000 --directory web
npm run serve:https    # https://localhost:4443 for camera/dictation from a phone (needs mkcert certs, see docs/desarrollo.md)
```

Then open `http://localhost:8000/`

### Build the iOS app (Mac only, needs Xcode 16+ and `brew install xcodegen`)

```bash
npm run ios         # regenerates ios/Quanto/Recursos/logica.js, runs XcodeGen, opens Xcode
npm run logica:ios  # only regenerates logica.js (run it after changing ocr.js, store.js or ahorro.js)
```

### Key development workflows

- **Clear Service Worker cache**: Change `CACHE_VERSION` in `web/assets/sw.js` to force a fresh cache
- **Validate JavaScript syntax**: `node -c web/assets/app.js`
- **Run the logic tests**: `npm test` (parser, live sweep, label frame detector, savings engine, compatibility scan, iOS logic bundle in `tests/`); `npm run test:swift` runs `ios/Pruebas/main.swift` against the pure Swift camera logic (swiftc, or Docker `swift:6.0-noble`)
- **After changing `ocr.js`, `store.js` or `ahorro.js`**: run `npm run logica:ios` and commit `ios/Quanto/Recursos/logica.js`; `npm test` fails while it is stale
- **Check for smart quotes**: `grep -P '[""''«»‹›„‚]' web/assets/app.js` (causes syntax errors)
- **Commit and deploy**: merge to `main` → `.github/workflows/static.yml` publishes only `web/` to GitHub Pages (Pages source must be "GitHub Actions"). See `docs/despliegue.md`

### Disabling browser autocomplete

When adding input fields, always include `autocomplete="off"` to prevent credit card autocomplete or other unwanted suggestions. Example:
```html
<input type="text" autocomplete="off" />
```

## Architecture

### File Structure

```
/
├── package.json            # Shortcuts only (serve, test, catalogo, logica:ios, ios, worker:dev); no dependencies
├── web/                    # The PWA. Only this folder is published to GitHub Pages
│   ├── index.html          # App shell (5 screens, modals, navbar)
│   ├── manifest.json       # PWA metadata (start_url/scope /compras/)
│   ├── assets/
│   │   ├── app.js          # UI logic, event delegation, render functions; also holds the small helpers ($, $$, fmt, esc, toast, icon)
│   │   ├── ocr.js          # Shared OCR module: image preprocessing + label parser
│   │   ├── vivo.js         # Live sweep logic: cluster OCR lines into price tags, track them across frames (pure, tested)
│   │   ├── marco.js        # Label frame detector, document-scanner style: white-paper masks at several brightness levels + "black ink on white paper" grid → the price tag rectangle (pure, tested)
│   │   ├── tokens.css      # Design system (colors, typography, layout)
│   │   └── sw.js           # Service Worker (network-first caching)
│   ├── data/
│   │   ├── store.js        # Data layer: localStorage + sync queue + price memory, budgets, settings, backup
│   │   ├── ahorro.js       # Savings engine: product stats, price traffic light, summary, frequents, store comparison, tips (pure, tested)
│   │   ├── api.js          # searchProduct (local catalog) + searchByBarcode (Open Food Facts) + leerEtiqueta (Worker)
│   │   ├── nativo.js       # Bridge to a Capacitor plugin (QuantoNativo); legacy, the SwiftUI app does not use it; returns null/false on the web
│   │   └── catalogo.json   # Product catalog: seed + weekly GitHub Action updates
│   └── lab/etiquetas.html  # Internal label-testing page (not linked from the app): upload photos, see OCR + parse results
├── tests/                  # Node tests of the pure logic, run with `npm test`
│   ├── parser-test.mjs     # Label parser
│   ├── vivo-test.mjs       # Live sweep clustering + tracking
│   ├── marco-test.mjs      # Label frame detector on synthetic shelves (rotated, yellow, distractors, uneven light, tag on a promo card, tag as white as the shelf, speed)
│   ├── ahorro-test.mjs     # Savings engine; `node tests/ahorro-test.mjs seed.json` dumps localStorage as a seed for browser tests
│   ├── compat-test.mjs     # Static scan of web/ for JS/CSS that breaks on iOS 15 / Chrome 90 (lookbehind, color-mix, dvh without fallback, inputs < 16 px…)
│   └── logica-ios-test.mjs # logica.js is up to date and works with no DOM, only through QuantoLlamar
├── scripts/
│   ├── probar-swift.sh     # Compiles and runs ios/Pruebas/main.swift (pure camera logic) with swiftc or Docker
│   ├── logica-ios.mjs      # Bundles ocr.js + store.js + ahorro.js into ios/Quanto/Recursos/logica.js (classic script for JavaScriptCore)
│   ├── fetch-catalogo.mjs  # Catalog fetcher (weekly GitHub Action, or `npm run catalogo`) -> web/data/catalogo.json
│   ├── catalogo-report.json# Per-source report written by the fetcher
│   └── servidor-https.py   # HTTPS dev server for web/ (mkcert certs in repo root, gitignored)
├── worker/                 # Optional Cloudflare Worker: label reader with Claude (see worker/README.md)
│   ├── src/index.js        # POST {imagen, tipo} -> {precio, contenido, unidad, unidades, nombre, confianza}
│   └── wrangler.toml       # ORIGENES_PERMITIDOS, MODELO; secrets: ANTHROPIC_API_KEY, LECTOR_TOKEN
├── ios/                    # iPhone app in SwiftUI (see ios/README.md)
│   ├── Pruebas/main.swift  # Tests of the pure Swift camera logic (npm run test:swift); not part of the app target
│   ├── project.yml         # XcodeGen project (iOS 17+, iPhone, bundle app.quanto.compras); Quanto.xcodeproj and Info.plist are generated, not committed
│   └── Quanto/
│       ├── App/            # QuantoApp (@main), RaizView (TabView), Navegacion (@Observable tab/scanner/routes)
│       ├── Nucleo/         # MotorJS (JSContext + logica.js, localStorage volcado a datos.json), Datos (@Observable facade), Modelos (Codable), Migracion (old Capacitor data), Catalogo, Formato
│       ├── Camara/         # BarridoModelo/BarridoView (AVFoundation + Vision sweep), EtiquetasVivo (port of vivo.js), Cuadrilatero + CalidadCuadro (pure, tested in ios/Pruebas), MarcoEtiqueta, LectorEtiqueta
│       ├── Servicios/      # AppleIA (Foundation Models, typed results), Recordatorios (EventKit)
│       ├── Vistas/         # Inicio, Comparar (+Comparador model), Escaner (+EscanerSesion), Listas, ListaDetalle, items, Ahorro (Charts), Ajustes, Componentes
│       ├── Atajos/         # App Intents for Siri/Shortcuts
│       └── Recursos/       # logica.js (GENERATED by scripts/logica-ios.mjs), Assets.xcassets
├── docs/                   # Spanish docs: arquitectura, desarrollo, despliegue, api-contract
└── .github/
    ├── workflows/static.yml              # Publishes web/ to Pages on push to main, manual, and after the catalog bot
    ├── workflows/actualizar-catalogo.yml # Weekly cron (Mon 09:00 UTC) + manual dispatch
    └── pull_request_template.md
```

All paths below in this file are relative to `web/` unless they start with another top-level folder.

### Layers

**1. Presentation** (`index.html` + `assets/tokens.css`)
- 5 screens: home, comparar, escanear, listas, ahorro (tabs Resumen / Precios / Compras)
- Navigation via `data-view` attribute and `data-goto` buttons
- Bottom sheet modal for actions
- Navbar with 4 items (fixed at bottom)
- Color tokens: `--brand` (#c41e1e), `--brand-deep` (#8b1515), `--on-brand` (#fff)

**2. Logic** (`assets/app.js`)
- Render functions for each screen
- Event delegation through main `document.addEventListener("click")`
- Wizard for adding items (multi-step form)
- OCR parsing with Tesseract.js (loaded from CDN on demand)
- State management via `state` object (not persisted; render functions fetch from store)

**3. Helpers** (top of `assets/app.js`)
- DOM: `$()`, `$$()`
- Format: `fmt()` (price), `fmtNorm()` (price per 100, 3 decimals under $1), `esc()` (HTML escape); `parseNumero()` comes from `ocr.js`
- UI: `toast()`, `icon()`

**4. Data** (`data/store.js`)
- Single source of truth: localStorage
- Three price states: `estimado`, `verificado_en_tienda`, `facturado`
- Multiple shopping lists with items
- Sync queue for future backend integration
- Core exports:
  - Lists: `getListas()`, `crearLista()`, `getListaActivaId()`, `actualizarLista()`, `setPresupuesto()` (lists carry `comercio_principal` and `presupuesto`)
  - Items: `guardarProducto()`, `getLista()`, `eliminarItem()`
  - Totals: `calcularTotales()`
  - History: `getHistorialListasCerradas()`
  - Price memory: `registrarPrecio()`, `getPrecios()`, `claveProducto()`, `precioNormalizado()`. Observations are recorded automatically by `verificarEnTienda`, `facturarItem`, `guardarProducto` (when created already verified/invoiced) and `guardarComparacion`; duplicates (same key, store, price within 6 h) collapse. Store = item.comercio → list.comercio_principal → ajustes.tienda_habitual
  - Settings: `getAjustes()` / `setAjustes()` (`tienda_habitual`, `presupuesto_defecto`)
  - Backup: `exportarDatos()` / `importarDatos(json, "fusionar"|"reemplazar")`

**4b. Savings engine** (`data/ahorro.js`, pure functions over the store)
- `estadisticasProducto(nombre)`: last / minimum / habitual (median) price per 100 g/ml (or per package when no content), per store, trend, series. Product keys are fuzzy: `clavesCompatibles()` merges names sharing most words ("Leche Vita" ↔ "Leche entera Vita 1 L")
- `semaforoPrecio({nombre, precio, contenido, unidad})` → `bueno` / `normal` / `caro` / `sin_datos` with an explanatory text (≤ min → bueno; ≤ −5 % vs habitual → bueno; ≥ +8 % → caro)
- `resumenAhorro()`, `productosFrecuentes()` (interval between purchases, `toca` when due), `sugerenciasRecompra(listaId)`, `comparativaTiendas()`, `consejos({listaId})` (rule engine: caro, tienda, recompra, subida, caja, gasto, mes, inicio), `resumenParaCoach()` (plain text for Apple Intelligence)

**5. APIs** (`data/api.js`)
- `searchProduct(nombre)`: local catalog search
- `searchByBarcode(code)`: Open Food Facts, falls back to the local catalog
- `leerEtiqueta(canvas)`: sends the label photo to the Worker in `worker/` and returns the same shape as `parseEtiqueta`. Config (URL + optional token) lives in localStorage via `getLectorConfig()` / `setLectorConfig()`; `lectorDisponible()` is true when a URL is set and the device is online
- Stubs for phase 2: `compareOnline(productos)`, `syncData(items)`

**5b. Native bridge** (`data/nativo.js`, legacy)
- Written for the former Capacitor iOS app; the iPhone app is now SwiftUI (`ios/`) and does not load the web. Kept for a possible Android Capacitor build
- Single entry point to the device. `esNativo()`, `capacidades()` (cached: vision, codigoBarras, barrido, recordatorios, compartir, appleIntelligence, plataforma), `leerEtiquetaNativa(canvas, {rapido, nivelRapido, ladoMax})`, `interpretarEtiqueta(texto)`, `interpretarProducto(frase)`, `explicarComparacion(resumen)` (cached by text), `haptico(tipo)`, `mantenerPantalla(activo)`, `exportarRecordatorios(lista, items)`, `importarRecordatorios(lista)`, `compartir(texto, titulo)` (native sheet, else `navigator.share`, else clipboard)
- On the web every function returns `null`/`false` and `app.js` falls back to local logic. Android would implement the same Capacitor plugin name and methods
- `app.js` adds `html.nativo` at startup; `tokens.css` uses it for native-only tweaks. Anything written by Apple Intelligence is shown with a leading ✦ (`.ia-nota`)

**6. Offline** (`assets/sw.js`)
- Service Worker with network-first strategy
- Cache version: bumped each time to invalidate old caches
- Cleans up old cache versions on activation
- Falls back to cached `index.html` for missing documents

## Key Flows

### Comparador Manual (Manual Price Comparison)

1. User enters product data: name, price, quantity, unit
2. App displays: total content (quantity × units), normalized price (per 100g/ml)
3. Results show ranking of cheapest product
4. Can add multiple products in sequence

Event delegation handles:
- `[data-goto]` → navigation
- `#addCompareRow` → add new product
- `#fillExample` → demo data
- `[data-quick]`, `[data-unit]` → quick input changes

### Comparador OCR (Camera Comparison)

The native paths below ("Barrido nativo", iOS `LectorEtiqueta` through `nativo.js`) describe the former Capacitor app and remain in `app.js` for a possible Android build. The current iPhone flow is in "iOS app" below.

Two modes on the camera screen, chosen with the chips on the stage and remembered in localStorage (`quanto.scan_modo`):

- **Label frame (document-scanner style)**: the goal is to read only the price tag, never the rest of the shelf.
  - Detector (`marco.js`), tuned on real Supermaxi shelf photos: (1) per-pixel luminance and saturation; (2) "white paper" masks (bright **and** unsaturated) at a ladder of thresholds plus any-colour masks at Otsu for yellow/red tags; (3) connected components with holes filled; (4) a cell grid of "black ink next to white paper" (`rejillaTexto`) gives each candidate a text density and also yields text-block candidates (`bloquesDeTinta`) for tags exactly as white as the shelf they sit on, with side-by-side blocks of the same row merged; (5) score = rectangularity⁴ × whiteness × √area × centre × text density × border penalty; (6) nesting: an outer rectangle loses to the inner one only if it is "dirty" (coloured like the blue promo card, or not rectangular), otherwise the outer one is the complete tag and wins. Components spanning the whole image (shelf strips) are skipped. `detectarEtiquetas(img, { diagnostico: true })` returns every raw candidate for debugging.
  - Web / Captura mode: `cicloMarco()` runs `mejorEtiqueta()` from `marco.js` on a 256 px copy of each frame every ~180 ms, `dibujarMarco()` draws the quad on `#marcoOverlay` (white dashed while acquiring, green when stable for `MARCO_ESTABLE` frames). `capturarEtiqueta()` and `cicloAuto()` read `recorteDeMarco()` (full-res crop of the tag) and fall back to the guide crop `capturarFrame()` when no tag is detected. With Auto on, a stable frame triggers the read and one reading is enough.
  - iOS: `LectorEtiqueta.leer(marco: true)` detects rectangles with Vision (`MarcoEtiqueta.peticion()`), runs a fast text pass to locate price-like numbers and picks the innermost rectangle that contains one (`MarcoEtiqueta.etiqueta()`; falls back to the biggest centered), straightens it (`CIPerspectiveCorrection`) and OCRs only that; if the frame has no digits it reads the whole image. In the native sweep (SwiftUI app), `BarridoModelo` uses the virtual back camera (auto macro), near-range autofocus, 1.5–2x zoom and Vision `regionOfInterest` = `BarridoModelo.zona` (central band; boxes come back relative to it and are mapped with `Cuadrilatero.deZona`). `EtiquetasVivo.combinar()` takes tags from detected rectangles (`porMarcos`, which drops a rectangle containing another one with a price) and groups the remaining text by proximity, so a missing border no longer discards a tag. Barcodes (EAN/UPC) are detected every other frame and attached to the nearest tag (`asignarCodigos`). `SeguimientoVivo` confirms when the same price was read twice (price votes per track; the first word no longer matters), `MejorCuadro` keeps the sharpest, stillest crop per track (Laplacian variance + gyroscope) and delivers it within 0.6 s; that crop is re-read with `.accurate`. `GuiaBarrido` shows hints with hysteresis (quieto, poca luz → torch button, reflejo, acércate, borroso, código sin precio). With a barcode, `Comparador.afinar` fills name/content from the catalog first; the label only supplies the price. **Marco / Libre** ignores rectangles entirely. Pure camera logic is tested with `npm run test:swift`.
  - `web/lab/etiquetas.html` shows the detected frame(s), the crop and what is read, for debugging real photos.
- **Barrido nativo** (iOS app, default when `capacidades().barridoNativo`): `renderBarridoNativo()` shows a card and opens the SwiftUI camera (`abrirBarridoNativo`). Vision, rectangles, clustering and tracking run in Swift (`EtiquetasVivo.swift`, a port of `vivo.js`, plus `MarcoEtiqueta.swift`); each confirmed label arrives as a `barridoEtiqueta` event and `incorporarEtiquetaNativa()` parses it with `parseEtiqueta`, dedupes by `firmaDe`, adds it to `scanSession.capturas`, refines with Apple Intelligence and sends chips back to the overlay (`enviarChipsNativos` → `actualizarEtiquetasNativas`). `barridoToque` on a confirmed label closes the camera and opens `openCapturaSheet`.
- **Barrido** (WebView fallback when the plugin has no native camera): `cicloBarrido()` sends full frames to Vision every ~100 ms with `ia: false`; `agruparEtiquetas()` in `vivo.js` clusters the OCR lines into price tags and parses each; `Seguimiento` tracks them across frames and confirms a tag on its 2nd sighting; confirmed tags enter `scanSession.capturas` once (`incorporarPista`) with a cropped thumbnail, then `refinarConIA()` asks Apple Intelligence to reread that tag's text (name, content, pack; never the price; skipped if the user edited the capture). `dibujarOverlay()` draws boxes and price-per-100 chips on `#scanOverlay`, best in green; tapping a box confirms it immediately or opens `openCapturaSheet`. Pause chip stops the loop; the tray and verdict below are the same as in capture mode.
- **Captura** (manual button, plus optional Auto):

1. User captures product label
2. `leerDatosEtiqueta(canvas)` in `app.js` picks the reader:
   - **Native** (only inside the Capacitor app, via `data/nativo.js`): Vision OCR returns text plus per-word boxes and any barcode; if the device has Apple Intelligence the plugin also returns an `ia` interpretation (fuente `apple`), otherwise `parseEtiqueta` runs on the Vision text (fuente `vision`). With a barcode, `completarPorCodigo()` fills missing name/content from `searchByBarcode()` (price always comes from the label)
   - **Lector IA** (if configured in the "Lector IA" sheet on the camera screen and online): `services.leerEtiqueta()` posts the JPEG to the Cloudflare Worker, Claude returns structured JSON. Any failure falls back to the local path and shows one toast per minute at most.
   - **Local OCR**: Tesseract.js extracts text, then `parseEtiqueta` in `ocr.js` extracts price ("$3", "3.50", "3,50"), content (g, ml, units), pack count and a product name
   - **Supermaxi tag format** (handled by `parseEtiqueta` for every reader): abbreviated name in 1-2 uppercase lines right before "EXENTO DE IVA" (`nombreDeGondola`, so text from the can above is ignored); printed 12-digit code → EAN-13 with check digit (`completarEAN`, returned as `codigo` and used by `completarPorCodigo`); big member price "AFILIADO" with raised cents ("0.⁷⁹", joined from the text or from word boxes in `extraerPistas`) wins over the small "NO AFILIADO" price, returned as `precioNoAfiliado` and shown on the scan card; OCR slips like "US.80.95" / "US 51.93" / "US 149" (the "$" read as 8/5 or lost) and "1.8U" (0 read as U) are normalised. Apple Intelligence and the Worker prompts carry the same rule; if Apple Intelligence picks the "NO AFILIADO" price, the parser's big price wins
3. Auto mode detects a stable frame with the cheap reader (Vision when native, Tesseract otherwise), then confirms that single frame with Apple Intelligence or the Lector IA when available (one call per capture, not per cycle)
4. Results show ranking; when native with Apple Intelligence, `explicarVeredicto()` appends a short natural-language explanation (`.ia-nota`) after the comparison settles (700 ms debounce, cached per summary)

### Listas (Shopping Lists)

Each row shows price per 100 g/ml and a price traffic light (`semChip`) from the memory; the list card shows a budget bar (`htmlPresupuesto`: grey = estimated total, green/amber/red = what is already in the cart) when the list has `presupuesto`. The item sheet shows what the memory knows (`htmlMemoriaItem`).

List options (⋯) also offer: name, store and budget; **Enviar a Recordatorios** / **Traer pendientes de Recordatorios** (native only, EventKit via `nativo.js`; items import with `fuente: "recordatorios"`, duplicates unchecked by `buscarItemSimilar`) and **Compartir lista** (`textoLista()` → native share sheet, `navigator.share` or clipboard).

1. Create new list (with optional store name)
2. Add items manually (5-step wizard in `openAddItemSheet`) or from comparador. In the wizard, leaving the name step with a phrase that contains numbers calls `interpretarProducto()` (Apple Intelligence) and prefills price, quantity and content; the summary step re-renders from `wizard.datos`
3. Each item has state: `estimado` → `verificado_en_tienda` → `en_carrito` → `facturado`
4. Close list when done shopping (records actual total paid)
5. The closed list appears in Ahorro → Compras

### Ahorro (Savings guide, `renderAhorro`)

- **Resumen**: KPIs (this month vs last, average ticket, saved by comparing, shelf vs checkout), Apple Intelligence coach note when native (`pedirConsejoCoach` → `redactarConsejo`), tips (`tipCard`, clickable: goto or add product), restock chips (`sugChip` → `agregarSugerido`), store comparison, top spend (90 days), most-bought products
- **Precios**: searchable list of every product in the memory with sparkline, trend arrow and minimum; tap → `openPrecioSheet` with stores and history
- **Compras**: closed lists with total paid vs expected (immutable)
- Home shows a compact version (`renderHomeAhorro`, `renderHomeRecompra`) and the settings button (`openAjustesSheet`: habitual store, default budget, Lector IA on web, backup export/import)

## iOS app (SwiftUI, `ios/`)

- **One logic, two UIs**: `scripts/logica-ios.mjs` turns `ocr.js`, `store.js` and `ahorro.js` into one classic script (each module in its own function, imports resolved) plus an in-memory `localStorage` (`QuantoAlmacen.cargar/volcar/sucio`) and `QuantoLlamar(nombre, argsJSON) → JSON {r}`. Extra helpers there: `leerVision(texto, palabras, precioRespaldo)` and `importarDesdeWeb(crudo)`. Never edit `logica.js` by hand
- **MotorJS** (`@MainActor`): loads `logica.js`, `llamar(fn, args)` / `valor(T.self, fn, args)` (decoder uses `.convertFromSnakeCase`), persists to `Application Support/Quanto/datos.json` after every write (same `justo:*` keys as the web, so backups are interchangeable)
- **Datos** (`@MainActor @Observable`, `Datos.compartido`): every read touches `revision`, every write bumps it, so SwiftUI re-renders. Views get it with `@Environment(Datos.self)`; sheets and covers re-inject with `.entorno()`
- **Comparador** (`@Observable`): `filas` (manual or scanned), `ranking(datos)`, `afinar()` (Apple Intelligence rereads name/content/pack, never price; barcode → Open Food Facts). **EscanerSesion** feeds confirmed labels from `BarridoModelo` into it and sends chips back to the overlay
- **Migration**: same bundle id as the Capacitor app, so `MigracionWeb` opens a hidden WKWebView on `capacitor://localhost`, reads `justo:*` from its localStorage and merges by id (first launch, or Ajustes → Traer datos de la versión anterior)
- **Apple Intelligence** (`AppleIA`, iOS 26+, guarded by `canImport(FoundationModels)`): typed `Etiqueta`, `Producto`, `Nota`; everything it writes is shown with ✦ (`NotaIA`)
- **Siri / Shortcuts** (`Atajos/`): add to list (with phrase parsing), open scanner, list total
- Swift style: Spanish names, iOS 17 APIs (Observation, `ContentUnavailableView`, `sensoryFeedback`, Charts), Swift 5 language mode. Closures that `BarridoModelo` calls on the main thread wrap MainActor work in `MainActor.assumeIsolated`

## Important Implementation Details

### Event Delegation

All click handlers use event delegation through `document.addEventListener("click")` to handle dynamically created elements. This prevents listeners from being attached before elements exist.

Example:
```javascript
document.addEventListener("click", (e) => {
  const nav = e.target.closest("[data-goto]");
  if (nav) {
    goto(nav.dataset.goto);
    return;
  }
  // ... more handlers
});
```

### Render Functions

Each screen has a render function that regenerates HTML from state/store data:
- `renderHome()`
- `renderCompareRows()` + `renderResultadosComparacion()`
- `renderEscaner()` + `renderScanTray()`
- `renderListas()`
- `renderAhorro()` (tabs: `htmlResumen()`, `htmlPrecios()`, `htmlCompras()`)

These functions:
1. Query data from `data/store.js`
2. Generate HTML
3. Inject into DOM
4. Attach event listeners (in render function, after elements exist)

### Sheet Modal

Bottom sheet (modal) for detailed actions. Usage:
```javascript
function openSomeSheet() {
  const content = `<div>...</div>`;
  openSheet(content);
  // Now add event listeners to #someBtn within the sheet
}
```

### State Object

Temporary UI state (not persisted):
```javascript
const state = {
  view: "home",
  scanReturnTo: "home",
  compareRows: [],
  compareStep: 0,
  // ...
};
```

Rendering functions always fetch fresh data from `data/store.js` rather than relying on state.

### Service Worker Cache Invalidation

When making changes to assets, bump `CACHE_VERSION` in `assets/sw.js`:
```javascript
const CACHE_VERSION = "v7-syntax-fixed";  // Change this
```

The Service Worker will:
1. Detect the new version on next visit
2. Delete old cache versions
3. Fetch fresh assets

Users may need to refresh twice or visit in incognito mode to see changes immediately.

## Extending the App

### Add a new screen

1. Add `<section class="screen" id="view-xyz">` to `index.html`
2. Create `renderXyz()` function in `assets/app.js`
3. Add route to `renderView(view)` switch
4. Add navigation button with `data-goto="xyz"`

### Connect to APIs (Phase 2)

Implement the stubs in `data/api.js`:
```javascript
export const services = {
  async searchByBarcode(code) {
    // Call barcode API
  },
  async searchProduct(nombre) {
    // Call product search API
  },
  // ...
};
```

Then update store.js to use these services in sync queue processing.

### Add new data model

1. Add localStorage keys in `data/store.js`
2. Create getter/setter functions
3. Add to sync queue if backend sync needed
4. Update render functions to display new data

## CSS Architecture (tokens.css)

Design tokens as CSS variables:
- **Colors**: `--brand`, `--brand-deep`, `--on-brand`, `--ink-1` through `--ink-3`, `--bg-*`
- **Typography**: `--text-xs`, `--text-sm`, `--text-base`, `--text-lg`, `--text-xl`, `--display`
- **Spacing**: `--spacing-xs` through `--spacing-xl`
- **Shadows**: `--shadow-sm`, `--shadow`, `--shadow-lg`

Light/dark mode:
```css
@media (prefers-color-scheme: dark) {
  :root {
    --brand: #ff6b6b;  /* Lighter red for dark mode */
    /* ... */
  }
}
```

## Common Issues & Fixes

| Issue | Fix |
|-------|-----|
| SyntaxError: Invalid character | Smart quotes (", ") in code. Replace with `"` |
| Clicks don't work on new buttons | Check that button is in HTML and event delegation is set up |
| Old cached code still showing | Bump `CACHE_VERSION` in `sw.js` |
| Inputs autocompleting credit cards | Add `autocomplete="off"` to input elements |
| UI state lost on page reload | That's correct—state is temporary. Data persists in localStorage via `data/store.js` |

## Testing the UI (without external tools)

1. Open DevTools (F12)
2. Click buttons and verify:
   - Navigation works (screen changes)
   - Data persists (reload page, data still there)
   - Offline works (disable network in DevTools, reload, features still work)
   - Modals open/close correctly
3. Test OCR: open `/lab/etiquetas.html` on the local server and upload label photos to see the OCR text and parsed result
4. Test mobile: use DevTools device emulation (iPhone/Android)

## Code style notes

- No comments needed for obvious code
- Variable names are descriptive (`nombreListaActiva`, `estado_compra`)
- Spanish function/variable names throughout (keep consistent)
- Imports at top of `app.js` from `data/store.js`
- Prefer arrow functions for callbacks
- Use `?.` optional chaining for safe DOM queries
- Use `closest()` for event delegation, not repeated `parent` traversal

## Current state

- ✅ All 5 screens functional
- ✅ Offline-first with Service Worker
- ✅ PWA installable
- ✅ OCR with Tesseract.js
- ✅ Price comparison logic
- ✅ Shopping list management
- ⏳ API integration (prepared, not implemented)
- ⏳ Multi-user sync (design ready, not implemented)
