# Familien-Dashboard

Gemeinsamer Tagesplan für die Familie als installierbare Web-App.

- `index.html` – die ganze App (Oberfläche und Logik)
- `sw.js` – Service Worker (Offline-Start, Benachrichtigungen)
- `vendor/supabase.js` – Supabase-Bibliothek für die Live-Aktualisierung
- `supabase/functions/daily-push` – verschickt die tägliche Einladung zur Tagesbesprechung; der Zeitplan (`fd-daily-push`) läuft in der Datenbank
- `icon-*.png` – App-Symbole

Daten liegen in Supabase (Projekt „Familie“). Jede Familie hat einen eigenen, geheimen Einladungslink; im Code stehen keine Familiendaten und keine geheimen Schlüssel.
