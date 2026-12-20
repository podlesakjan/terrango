# Hex Colors & Map Styling Specification

Tento dokument slouží jako centrální specifikace a zdroj pravdy pro vizuální stylování hexagonů na mapě v herním klientovi (Web a Mobilní aplikace).

Hodnoty barev jsou definovány zvlášť pro Web (Leaflet) a pro Mobilní aplikaci (Mapbox), aby odpovídaly možnostem a grafickému podkladu dané platformy.

---

## 1. Mobilní aplikace (Mapbox)

Zdrojový kód konstant: `apps/mobile/lib/core/theme/hex_theme.dart`  
Použití: `apps/mobile/lib/presentation/screens/map/map_screen.dart`

### Paleta barev

| Stav / Účel | Barva výplně (`fillColor`) | Barva ohraničení (`strokeColor`) | Šířka ohraničení (`strokeWidth`) | Průhlednost výplně (`fillOpacity`) |
| :--- | :--- | :--- | :--- | :--- |
| **Vlastní (`owned`)** | `#2196F3` | `#1976D2` | `2.2` | `0.4` |
| **Nepřátelský (`enemy`)** | `#E53935` | `#D32F2F` | `2.2` | `0.4` |
| **Volný / Neutrální (`free`)** | `transparent` (`rgba(0,0,0,0)`) | `#757575` | `2.2` | `0.0` (plně průhledný) |
| **Aktuální pozice hráče (`current`)** | — *(použije barvu stavu)* | `#FFD54F` | `3.4` | — |

*Poznámka: Průhlednost ohraničení je fixně `0.95`.*

---

## 2. Webový klient (Leaflet)

Zdrojový kód konstant: `apps/web/src/config/hexTheme.ts`  
Použití: `apps/web/src/components/TacticalMap.tsx`

### Paleta barev

| Stav / Účel | Barva výplně (`fillColor`) | Barva ohraničení (`strokeColor`) | Šířka ohraničení (`weight`) | Průhlednost výplně (`fillOpacity`) |
| :--- | :--- | :--- | :--- | :--- |
| **Vlastní (`owned`)** | `#2196F3` | `#2196F3` | `1.5` | `0.35` |
| **Nepřátelský (`enemy`)** | `#E53935` | `#E53935` | `1.5` | `0.35` |
| **Volný / Neutrální (`free`)** | `transparent` | `#64748B` | `1.5` | `0.0` (plně průhledný) |
| **Vybraný hex (`selected`)** | — *(použije barvu stavu)* | `#38BDF8` | `3.0` | `0.65` |

---

## Pravidla pro úpravy

1. Při změně barevného schématu nejprve aktualizujte tabulky v tomto dokumentu.
2. Následně upravte příslušné konfigurační konstanty v:
   - Web: `apps/web/src/config/hexTheme.ts`
   - Mobil: `apps/mobile/lib/core/theme/hex_theme.dart`
