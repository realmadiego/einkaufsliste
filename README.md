# DiLa

Gemeinsame App von Diego und Laura: Einkaufsliste und je eine To-do-Liste, Versand per WhatsApp oder SMS, PDF, Mitteilungen.

- `index.html`: die ganze App
- `config.js`: Supabase-URL und öffentlicher Schlüssel
- `supabase/schema.sql`: Datenbank, einmal im SQL-Editor ausführen
- `jspdf.umd.min.js`: jsPDF 2.5.1 (MIT)

Wer den Link mit `#liste=…` hat, kann die Liste sehen und ändern. Den Link also nur untereinander teilen.

## Mitteilungen

1. `supabase/push.sql` im SQL-Editor ausführen.
2. Edge Function `einkauf-push` mit dem Inhalt von `supabase/functions/einkauf-push/index.ts` anlegen und «Verify JWT» ausschalten.

Die App zeigt den Schalter erst, wenn die Funktion antwortet.

## Mitteilungen pro Seite und Erinnerungen

1. `supabase/todo.sql` im SQL-Editor ausführen. Das richtet auch den Zeitplan ein, der jede Minute nach fälligen Erinnerungen schaut. Bei einem anderen Supabase-Projekt die Adresse in der Datei anpassen.
2. Den Code der Edge Function `einkauf-push` durch den aktuellen Inhalt ersetzen, «Verify JWT» bleibt aus.

Bis dahin funktionieren die To-do-Seiten ohne Glocke und ohne Mitteilungen.
