# ID.7 Tacho

Eigener Tacho und Auswertungen für den VW ID.7: iPhone-App (SwiftUI) und Web-App.
Die Daten kommen über einen Bluetooth-OBD-Adapter (BLE) aus dem Auto.
Ein kleines Wochenendprojekt, gebaut mit Claude.

**Kein Angebot von Volkswagen.** Nutzung auf eigene Gefahr. Während der Fahrt nicht bedienen.

## Was die iPhone-App zeigt
- Tacho mit Live-Werten, Leistung, Rekuperation, Effizienz und Eco-Tempo
- Ladestand, Reichweite, Akkutemperatur, geschätzte maximale Ladeleistung
- Fahrten mit Verbrauch und Rekuperation
- Zellspannungen und Temperaturen
- Fehlerspeicher (nur lesen)

Die iPhone-App sendet an das Auto nur Lese-Abfragen (UDS-Dienste 22 und 19). Sie löscht und verändert nichts.

## Erprobt mit
- ID.7 Pro Tourer (77 kWh), Adapter „IOS-Vlink“ (BLE)

Bei anderen Modellen können Werte fehlen oder falsch sein. Manche Werte sind am ID.7 noch nicht bestätigt
(Kommentare im Quelltext). Die Ladeleistung ist eine Schätzung.

## iPhone-App selbst bauen
Du brauchst einen Mac mit Xcode, ein iPhone ab iOS 17 (Live-Aktivität und CarPlay-Anzeige ab iOS 18) und eine Apple-ID.

1. `ios/ID7Tacho.xcodeproj` in Xcode öffnen.
2. Bei beiden Targets (App und Widget) unter *Signing & Capabilities* das eigene Team wählen.
3. In den *Build Settings* des Projekts `APP_BUNDLE_ID` durch eine eigene Kennung ersetzen (statt `com.example.id7tacho`).
4. iPhone anschließen, Entwicklermodus einschalten, starten.

Mit kostenloser Apple-ID läuft die App 7 Tage, danach neu installieren.
`xcodegen` bitte nicht ausführen: `project.yml` ist älter und kennt das Widget nicht.

## Web-App
`index.html` über HTTPS öffnen: Chrome auf Android oder am Computer, auf dem iPhone im Browser „Bluefy“.
Ihr Funktionsumfang kann von der iPhone-App abweichen.

## Datenschutz
Fahrten bleiben auf dem Gerät. Ist im Tab „Adapter“ die Straßentyp-Erkennung eingeschaltet, gehen während der
Fahrt grobe Kachel-Koordinaten (etwa 2 km) ohne Kennung an overpass-api.de; der Server sieht dabei die IP-Adresse.

## Lade-App
Die Warnung bei niedrigem Ladestand kann eine Lade-App öffnen. Voreingestellt ist ein Kurzbefehl namens
„Spitzenlader“; im Tab „Adapter“ lässt sich ein eigener Link eintragen. Sonst öffnet sich Apple Karten.

## Quellen
PID-Definitionen für die MEB-Plattform: [OBDb](https://github.com/OBDb) (CC BY-SA 4.0) und
[WiCAN](https://github.com/meatpiHQ/wican-fw). Für übernommene Daten gelten deren Lizenzbedingungen.

## Lizenz
MIT, siehe [LICENSE](LICENSE). Daten von OBDb und WiCAN behalten ihre eigenen Lizenzen.
