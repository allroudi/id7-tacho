# ID.7 Tacho – iOS-App (SwiftUI, CoreBluetooth)

Native Version der Web-App. Nur lesend (UDS-Dienst 22), keine Schreib-/Löschbefehle.

## Auf dem Mac bauen
1. `brew install xcodegen`
2. In diesem Ordner: `xcodegen` → erzeugt `ID7Tacho.xcodeproj`
3. Projekt öffnen, bei *Signing & Capabilities* die eigene Apple-ID als Team wählen und eine eigene Bundle-ID eintragen (statt `com.example.id7tacho`).
4. iPhone anschließen, als Ziel wählen, starten (Entwicklermodus am iPhone aktivieren).

## Auto-Verbindung
- Beim ersten Start sucht die App BLE-Adapter und verbindet sich mit dem ersten passenden (Name enthält vlink/obd/…); sonst Auswahl im Tab „Adapter“.
- UUID und Name werden lokal (UserDefaults) gemerkt. Danach verbindet iOS automatisch, sobald der Adapter in Reichweite ist; bei Verbindungsverlust wird sofort neu verbunden (auch im Hintergrund, `bluetooth-central`).

## Stand
Portiert: Verbindung, Geschwindigkeit, Leistung, Ladestand, Reichweite, Akku-Temperatur, Spannung, Ladeerkennung, Zellenspannungen mit Auffälligkeiten.
Noch offen (Web-App hat sie): Eco-Tempo/Straßentyp (per GPS), Fehlerspeicher, Temperaturseite, Schnellladefähigkeits-Schätzung, Wert-Suche/Mitschnitt.

PID-Quellen: OBDb (CC BY-SA 4.0), https://github.com/OBDb
Hinweis: Dieser Code wurde ohne Xcode geschrieben und noch nicht kompiliert – kleine Compilerfehler beim ersten Build sind möglich.
