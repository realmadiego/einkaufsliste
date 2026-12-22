# Einkaufsliste

Gemeinsame Einkaufsliste für zwei: Artikel sortiert nach Abteilung, Versand per WhatsApp oder SMS, PDF.

- `index.html`: die ganze App
- `config.js`: Supabase-URL und öffentlicher Schlüssel
- `supabase/schema.sql`: Datenbank, einmal im SQL-Editor ausführen
- `jspdf.umd.min.js`: jsPDF 2.5.1 (MIT)

Wer den Link mit `#liste=…` hat, kann die Liste sehen und ändern. Den Link also nur untereinander teilen.

## Mitteilungen

1. `supabase/push.sql` im SQL-Editor ausführen.
2. Edge Function `einkauf-push` mit dem Inhalt von `supabase/functions/einkauf-push/index.ts` anlegen und «Verify JWT» ausschalten.

Die App zeigt den Schalter erst, wenn die Funktion antwortet.
