# Map Configuration Specification

Tento dokument slouží jako centrální specifikace a zdroj pravdy pro chování a nastavení mapy v herním klientovi (Mobilní aplikace i Web).

---

## 1. Parametry zobrazení a chování mapy

| Parametr | Hodnota | Popis |
| :--- | :--- | :--- |
| **Výchozí střed (Default Center)** | Lat: `50.0755`, Lng: `14.4378` | Praha – výchozí souřadnice při absenci GPS / zaměření |
| **Výchozí zoom (Default Zoom)** | `15.2` | Výchozí úroveň přiblížení mapy při fokusaci na hráče nebo hex |
| **Práh odzoomování (Zoomed Out Threshold)** | `11.0` | Při `zoom <= 11.0` se skryje mřížka hexů a zobrazí se upozornění pro zoom |
| **H3 Rozlišení (Resolution)** | `9` | H3 index resolution pro herní hexovou mřížku |
| **Viewport Sync Debounce** | `350 ms` | Prodleva před odesláním požadavku na viditelné hexy po pohybu mapy |
| **Viewport Sync Retry Delay** | `200 ms` | Prodleva před opakováním synchronizace viewportu při selhání |
| **Pending Hex Timeout** | `3 s` | Časový limit pro opakování požadavku na načtení čekajících hexů |
| **Location Heartbeat Interval** | `12 s` | Interval odesílání periodického updatu polohy na server |

---

## 2. Poloměr dotazování hexů (K-Ring Radius)

Počet prstenců okolo středu / polygonů ve viewportu:
* Pro mobilní polyfill viewport: základní rozšíření `kRing = 2`.
* Pro diskový rádius kolem středu:
  - `zoom < 13.0`: poloměr `6`
  - `zoom < 14.5`: poloměr `5`
  - `zoom >= 14.5`: poloměr `4`

---

## 3. Umístění konstant v kódu

- **Mobilní aplikace:** `apps/mobile/lib/core/config/map_config.dart`
- **Webový klient:** `apps/web/src/config/mapConfig.ts`
